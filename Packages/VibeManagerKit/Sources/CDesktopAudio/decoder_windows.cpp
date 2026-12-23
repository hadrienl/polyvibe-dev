#if defined(_WIN32)

#include <initguid.h>
#include <windows.h>
#include <mmsystem.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <wrl/client.h>

#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "CDesktopAudio.h"

// Media Foundation's source reader (#508), loaded when a sound is read: the N editions of Windows
// do not have it.

using Microsoft::WRL::ComPtr;

namespace {

struct MediaFoundation {
  decltype(&MFStartup) startup = nullptr;
  decltype(&MFShutdown) shutdown = nullptr;
  decltype(&MFCreateMediaType) media_type = nullptr;
  decltype(&MFCreateSourceReaderFromURL) reader = nullptr;

  MediaFoundation() {
    HMODULE platform = LoadLibraryExW(L"mfplat.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    HMODULE reading = LoadLibraryExW(L"mfreadwrite.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!platform || !reading) return;
    startup = reinterpret_cast<decltype(startup)>(GetProcAddress(platform, "MFStartup"));
    shutdown = reinterpret_cast<decltype(shutdown)>(GetProcAddress(platform, "MFShutdown"));
    media_type =
        reinterpret_cast<decltype(media_type)>(GetProcAddress(platform, "MFCreateMediaType"));
    reader = reinterpret_cast<decltype(reader)>(
        GetProcAddress(reading, "MFCreateSourceReaderFromURL"));
  }
  bool is_there() const { return startup && shutdown && media_type && reader; }
};

const MediaFoundation &media_foundation() {
  static const MediaFoundation loaded;
  return loaded;
}

struct Apartment {
  HRESULT result = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  ~Apartment() {
    if (SUCCEEDED(result)) CoUninitialize();
  }
};

struct Session {
  HRESULT result = media_foundation().startup(MF_VERSION, MFSTARTUP_LITE);
  ~Session() {
    if (SUCCEEDED(result)) media_foundation().shutdown();
  }
};

std::wstring wide(const char *text) {
  const int length = MultiByteToWideChar(CP_UTF8, 0, text, -1, nullptr, 0);
  if (length <= 1) return {};
  std::wstring result(static_cast<size_t>(length), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text, -1, &result[0], length);
  result.resize(static_cast<size_t>(length) - 1);
  return result;
}

const DWORD audio = static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM);

struct Format {
  bool is_float = false;
  UINT32 rate = 0, channels = 0, bits = 0;
  size_t frame() const { return static_cast<size_t>(channels) * (bits / 8); }

  // One sample of one channel, between -1 and 1.
  float value(const BYTE *bytes) const {
    if (is_float) {
      float value;
      std::memcpy(&value, bytes, sizeof value);
      return value;
    }
    switch (bits) {
      case 8:
        return (static_cast<float>(bytes[0]) - 128) / 128;
      case 16: {
        int16_t value;
        std::memcpy(&value, bytes, sizeof value);
        return static_cast<float>(value) / 32768;
      }
      default: {
        // 24 or 32 bits: the highest bytes, in the highest of 32 bits.
        uint32_t value = 0;
        std::memcpy(reinterpret_cast<BYTE *>(&value) + (4 - bits / 8), bytes, bits / 8);
        return static_cast<float>(static_cast<int32_t>(value)) / 2147483648.0f;
      }
    }
  }
};

// What the samples read now are made of; false when they cannot be read.
bool read_format(IMFSourceReader *reader, Format &format) {
  ComPtr<IMFMediaType> given;
  GUID subtype;
  if (FAILED(reader->GetCurrentMediaType(audio, &given)) ||
      FAILED(given->GetGUID(MF_MT_SUBTYPE, &subtype)) ||
      FAILED(given->GetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, &format.rate)) ||
      FAILED(given->GetUINT32(MF_MT_AUDIO_NUM_CHANNELS, &format.channels)) ||
      FAILED(given->GetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, &format.bits))) {
    return false;
  }
  format.is_float = subtype == MFAudioFormat_Float;
  const bool is_known = format.is_float ? format.bits == 32
                                        : format.bits == 8 || format.bits == 16 ||
                                              format.bits == 24 || format.bits == 32;
  return is_known && format.rate > 0 && format.channels > 0;
}

// Asks for samples, decoded: integers, which every decoder gives, or floating-point ones.
bool choose_format(IMFSourceReader *reader, Format &format) {
  for (const GUID &subtype : {MFAudioFormat_PCM, MFAudioFormat_Float}) {
    ComPtr<IMFMediaType> wanted;
    if (FAILED(media_foundation().media_type(&wanted)) ||
        FAILED(wanted->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio)) ||
        FAILED(wanted->SetGUID(MF_MT_SUBTYPE, subtype)) ||
        FAILED(reader->SetCurrentMediaType(audio, nullptr, wanted.Get()))) {
      continue;
    }
    if (read_format(reader, format)) return true;
  }
  return false;
}

double duration_of(IMFSourceReader *reader) {
  PROPVARIANT value;
  PropVariantInit(&value);
  double seconds = 0;
  if (SUCCEEDED(reader->GetPresentationAttribute(
          static_cast<DWORD>(MF_SOURCE_READER_MEDIASOURCE), MF_PD_DURATION, &value)) &&
      value.vt == VT_UI8) {
    seconds = static_cast<double>(value.uhVal.QuadPart) / 10000000;
  }
  PropVariantClear(&value);
  return seconds;
}

polyvibe_audio_status read_sound(
    const std::wstring &path, double longest, std::vector<float> &sound, Format &format,
    double &duration) {
  ComPtr<IMFSourceReader> reader;
  if (FAILED(media_foundation().reader(path.c_str(), nullptr, &reader)) ||
      FAILED(reader->SetStreamSelection(
          static_cast<DWORD>(MF_SOURCE_READER_ALL_STREAMS), FALSE)) ||
      FAILED(reader->SetStreamSelection(audio, TRUE)) || !choose_format(reader.Get(), format)) {
    return POLYVIBE_AUDIO_FAILED;
  }
  duration = duration_of(reader.Get());
  if (duration > longest) return POLYVIBE_AUDIO_TOO_LONG;
  for (;;) {
    DWORD flags = 0;
    ComPtr<IMFSample> sample;
    if (FAILED(reader->ReadSample(audio, 0, nullptr, &flags, nullptr, &sample)) ||
        (flags & MF_SOURCE_READERF_ERROR)) {
      return POLYVIBE_AUDIO_FAILED;
    }
    // AAC's decoder says what it gives once it has read some of it.
    if (flags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED) {
      const UINT32 rate = format.rate;
      if (!read_format(reader.Get(), format) || (!sound.empty() && format.rate != rate)) {
        return POLYVIBE_AUDIO_FAILED;
      }
    }
    if (sample) {
      ComPtr<IMFMediaBuffer> buffer;
      BYTE *bytes = nullptr;
      DWORD length = 0;
      if (FAILED(sample->ConvertToContiguousBuffer(&buffer)) ||
          FAILED(buffer->Lock(&bytes, nullptr, &length))) {
        return POLYVIBE_AUDIO_FAILED;
      }
      for (size_t at = 0; at + format.frame() <= length; at += format.frame()) {
        float sum = 0;
        for (UINT32 channel = 0; channel < format.channels; channel++) {
          sum += format.value(bytes + at + channel * (format.bits / 8));
        }
        sound.push_back(sum / static_cast<float>(format.channels));
      }
      buffer->Unlock();
      if (static_cast<double>(sound.size()) > longest * format.rate) {
        duration = static_cast<double>(sound.size()) / format.rate;
        return POLYVIBE_AUDIO_TOO_LONG;
      }
    }
    if (flags & MF_SOURCE_READERF_ENDOFSTREAM) break;
  }
  duration = static_cast<double>(sound.size()) / format.rate;
  return sound.empty() ? POLYVIBE_AUDIO_FAILED : POLYVIBE_AUDIO_READY;
}

}  // namespace

polyvibe_audio_status polyvibe_audio_decode(
    const char *path, double longest, float **samples, size_t *count, uint32_t *rate,
    double *duration) {
  if (!media_foundation().is_there()) return POLYVIBE_AUDIO_MISSING;
  const Apartment apartment;
  const Session session;
  if (FAILED(session.result)) return POLYVIBE_AUDIO_MISSING;
  std::vector<float> sound;
  Format format;
  const polyvibe_audio_status status = read_sound(wide(path), longest, sound, format, *duration);
  if (status != POLYVIBE_AUDIO_READY) return status;
  *samples = static_cast<float *>(std::malloc(sound.size() * sizeof(float)));
  if (!*samples) return POLYVIBE_AUDIO_FAILED;
  std::memcpy(*samples, sound.data(), sound.size() * sizeof(float));
  *count = sound.size();
  *rate = format.rate;
  return status;
}

void polyvibe_audio_free(float *samples) { std::free(samples); }

void polyvibe_system_alert(void) {
  PlaySoundW(L"Notification.Default", nullptr, SND_ALIAS | SND_ASYNC | SND_NODEFAULT | SND_SYSTEM);
}

#endif
