#if defined(_WIN32)

#define COBJMACROS
#include <windows.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <mmreg.h>
#include <mmsystem.h>
#include <stdlib.h>
#include <string.h>

#include "CDesktopAudio.h"

#define RELEASE(object) do { if (object) IUnknown_Release((IUnknown *)(object)); } while (0)

// Declared by the SDK's headers, defined by none of its libraries for C.
static const GUID device_enumerator_class = {
    0xBCDE0395, 0xE52F, 0x467C, {0x8E, 0x3D, 0xC4, 0x57, 0x92, 0x91, 0x69, 0x2E}};
static const GUID device_enumerator_interface = {
    0xA95664D2, 0x9614, 0x4F35, {0xA7, 0x46, 0xDE, 0x8D, 0xB6, 0x36, 0x17, 0xE6}};
static const GUID audio_client_interface = {
    0x1CB9AD4C, 0xDBFA, 0x4C32, {0xB1, 0x78, 0xC2, 0xF5, 0x68, 0xA7, 0x03, 0xB2}};
static const GUID capture_client_interface = {
    0xC8ADBD64, 0xE71E, 0x48A0, {0xA4, 0xDE, 0x18, 0x5C, 0x39, 0x5C, 0xD3, 0x17}};

enum { RATE = 16000 };

static bool is_denied(HKEY root, const wchar_t *key) {
  wchar_t value[16] = {0};
  DWORD size = sizeof value;
  return RegGetValueW(root, key, L"Value", RRF_RT_REG_SZ, NULL, value, &size) == ERROR_SUCCESS &&
         _wcsicmp(value, L"Deny") == 0;
}

// Settings › Privacy & security › Microphone, for the machine, the user, and the applications that
// do not come from the Store. Read first: without a microphone, opening one would not say it.
static bool privacy_denies(void) {
#define CONSENT L"Software\\Microsoft\\Windows\\CurrentVersion\\CapabilityAccessManager\\ConsentStore\\microphone"
  return is_denied(HKEY_LOCAL_MACHINE, CONSENT) || is_denied(HKEY_CURRENT_USER, CONSENT) ||
         is_denied(HKEY_CURRENT_USER, CONSENT L"\\NonPackaged");
#undef CONSENT
}

typedef struct {
  IAudioClient *client;
  IAudioCaptureClient *capture;
} microphone_stream;

static void close_microphone(microphone_stream *stream) {
  if (stream->client) IAudioClient_Stop(stream->client);
  RELEASE(stream->capture);
  RELEASE(stream->client);
  stream->capture = NULL;
  stream->client = NULL;
}

// The default input, ready to start; Windows converts it to what Whisper hears.
static polyvibe_audio_status open_microphone(microphone_stream *stream) {
  IMMDeviceEnumerator *devices = NULL;
  IMMDevice *device = NULL;
  memset(stream, 0, sizeof *stream);
  if (privacy_denies()) return POLYVIBE_AUDIO_DENIED;
  HRESULT result = CoCreateInstance(
      &device_enumerator_class, NULL, CLSCTX_ALL, &device_enumerator_interface, (void **)&devices);
  if (SUCCEEDED(result)) {
    result = IMMDeviceEnumerator_GetDefaultAudioEndpoint(devices, eCapture, eConsole, &device);
  }
  if (FAILED(result)) {
    RELEASE(devices);
    return result == E_ACCESSDENIED ? POLYVIBE_AUDIO_DENIED : POLYVIBE_AUDIO_MISSING;
  }
  result = IMMDevice_Activate(
      device, &audio_client_interface, CLSCTX_ALL, NULL, (void **)&stream->client);
  if (SUCCEEDED(result)) {
    WAVEFORMATEX format = {0};
    format.wFormatTag = WAVE_FORMAT_IEEE_FLOAT;
    format.nChannels = 1;
    format.nSamplesPerSec = RATE;
    format.wBitsPerSample = 32;
    format.nBlockAlign = 4;
    format.nAvgBytesPerSec = RATE * 4;
    // Half a second of buffer, in units of 100 ns.
    result = IAudioClient_Initialize(
        stream->client, AUDCLNT_SHAREMODE_SHARED,
        AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY, 5000000, 0,
        &format, NULL);
  }
  if (SUCCEEDED(result)) {
    result = IAudioClient_GetService(
        stream->client, &capture_client_interface, (void **)&stream->capture);
  }
  RELEASE(device);
  RELEASE(devices);
  if (SUCCEEDED(result)) return POLYVIBE_AUDIO_READY;
  close_microphone(stream);
  return result == E_ACCESSDENIED ? POLYVIBE_AUDIO_DENIED : POLYVIBE_AUDIO_FAILED;
}

polyvibe_audio_status polyvibe_microphone_probe(void) {
  const HRESULT apartment = CoInitializeEx(NULL, COINIT_MULTITHREADED);
  microphone_stream stream;
  const polyvibe_audio_status status = open_microphone(&stream);
  if (status == POLYVIBE_AUDIO_READY) close_microphone(&stream);
  if (SUCCEEDED(apartment)) CoUninitialize();
  return status;
}

struct polyvibe_microphone {
  volatile LONG stopped;
  // Held by its thread and by whoever stops it: the last one frees it.
  volatile LONG holders;
  void (*heard)(void *, const float *, size_t);
  void (*release)(void *);
  void *context;
};

static void let_go(polyvibe_microphone *microphone) {
  if (InterlockedDecrement(&microphone->holders) == 0) free(microphone);
}

static bool is_stopped(polyvibe_microphone *microphone) {
  return InterlockedCompareExchange(&microphone->stopped, 0, 0) != 0;
}

// What was heard since the last time, handed over.
static HRESULT take_packets(polyvibe_microphone *microphone, IAudioCaptureClient *capture) {
  static const float silence[RATE / 10] = {0};
  UINT32 waiting = 0;
  HRESULT result = IAudioCaptureClient_GetNextPacketSize(capture, &waiting);
  while (SUCCEEDED(result) && waiting > 0 && !is_stopped(microphone)) {
    BYTE *data = NULL;
    UINT32 frames = 0;
    DWORD flags = 0;
    result = IAudioCaptureClient_GetBuffer(capture, &data, &frames, &flags, NULL, NULL);
    if (FAILED(result)) break;
    if (flags & AUDCLNT_BUFFERFLAGS_SILENT) {
      for (UINT32 left = frames; left > 0;) {
        const UINT32 part = left < RATE / 10 ? left : RATE / 10;
        microphone->heard(microphone->context, silence, part);
        left -= part;
      }
    } else if (frames > 0) {
      microphone->heard(microphone->context, (const float *)data, frames);
    }
    result = IAudioCaptureClient_ReleaseBuffer(capture, frames);
    if (SUCCEEDED(result)) result = IAudioCaptureClient_GetNextPacketSize(capture, &waiting);
  }
  return result;
}

static DWORD WINAPI record(void *argument) {
  polyvibe_microphone *microphone = argument;
  const HRESULT apartment = CoInitializeEx(NULL, COINIT_MULTITHREADED);
  microphone_stream stream;
  if (!is_stopped(microphone) && open_microphone(&stream) == POLYVIBE_AUDIO_READY) {
    if (SUCCEEDED(IAudioClient_Start(stream.client))) {
      while (!is_stopped(microphone) && SUCCEEDED(take_packets(microphone, stream.capture))) {
        Sleep(20);
      }
    }
    close_microphone(&stream);
  }
  if (SUCCEEDED(apartment)) CoUninitialize();
  microphone->release(microphone->context);
  let_go(microphone);
  return 0;
}

polyvibe_microphone *polyvibe_microphone_start(
    void (*heard)(void *, const float *, size_t), void (*release)(void *), void *context) {
  polyvibe_microphone *microphone = calloc(1, sizeof *microphone);
  if (!microphone) {
    release(context);
    return NULL;
  }
  microphone->holders = 2;
  microphone->heard = heard;
  microphone->release = release;
  microphone->context = context;
  HANDLE thread = CreateThread(NULL, 0, record, microphone, 0, NULL);
  if (!thread) {
    free(microphone);
    release(context);
    return NULL;
  }
  CloseHandle(thread);
  return microphone;
}

void polyvibe_microphone_stop(polyvibe_microphone *microphone) {
  if (!microphone) return;
  InterlockedExchange(&microphone->stopped, 1);
  let_go(microphone);
}

polyvibe_audio_status polyvibe_speaker_play(
    const int16_t *samples, size_t count, uint32_t rate, uint16_t channels,
    bool (*cancelled)(void *), void *context) {
  if (count == 0) return POLYVIBE_AUDIO_READY;
  if (count > MAXDWORD / sizeof *samples || channels == 0) return POLYVIBE_AUDIO_FAILED;
  WAVEFORMATEX format = {0};
  format.wFormatTag = WAVE_FORMAT_PCM;
  format.nChannels = channels;
  format.nSamplesPerSec = rate;
  format.wBitsPerSample = 16;
  format.nBlockAlign = (WORD)(channels * sizeof *samples);
  format.nAvgBytesPerSec = rate * format.nBlockAlign;
  HWAVEOUT output = NULL;
  const MMRESULT opened = waveOutOpen(&output, WAVE_MAPPER, &format, 0, 0, CALLBACK_NULL);
  if (opened != MMSYSERR_NOERROR) {
    return opened == MMSYSERR_BADDEVICEID || opened == MMSYSERR_NODRIVER ? POLYVIBE_AUDIO_MISSING
                                                                         : POLYVIBE_AUDIO_FAILED;
  }
  WAVEHDR header = {0};
  header.lpData = (LPSTR)samples;
  header.dwBufferLength = (DWORD)(count * sizeof *samples);
  polyvibe_audio_status status = POLYVIBE_AUDIO_FAILED;
  if (waveOutPrepareHeader(output, &header, sizeof header) == MMSYSERR_NOERROR) {
    if (waveOutWrite(output, &header, sizeof header) == MMSYSERR_NOERROR) {
      // A device unplugged may never finish: given up on a while after its end.
      const ULONGLONG deadline =
          GetTickCount64() + (ULONGLONG)count * 1000 / channels / (rate ? rate : 1) + 5000;
      status = POLYVIBE_AUDIO_READY;
      while (!(*(volatile DWORD *)&header.dwFlags & WHDR_DONE)) {
        if (cancelled(context)) {
          status = POLYVIBE_AUDIO_CANCELLED;
          break;
        }
        if (GetTickCount64() > deadline) {
          status = POLYVIBE_AUDIO_FAILED;
          break;
        }
        Sleep(15);
      }
    }
    // Silent at once, and the samples given back.
    waveOutReset(output);
    waveOutUnprepareHeader(output, &header, sizeof header);
  }
  waveOutClose(output);
  return status;
}

#endif
