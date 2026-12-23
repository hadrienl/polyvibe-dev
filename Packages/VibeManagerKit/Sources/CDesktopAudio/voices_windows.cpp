#if defined(_WIN32)

#include <windows.h>
#include <roapi.h>
#include <shcore.h>
#include <windows.foundation.h>
#include <windows.media.speechsynthesis.h>
#include <windows.storage.streams.h>
#include <winstring.h>
#include <wrl/client.h>

#include <cstdlib>
#include <string>

#include "CDesktopAudio.h"

// `Windows.Media.SpeechSynthesis` through its COM interfaces: C++/WinRT would ask for exceptions and
// coroutines the package's C++ does not use.

using Microsoft::WRL::ComPtr;
using namespace ABI::Windows::Foundation;
using namespace ABI::Windows::Foundation::Collections;
using namespace ABI::Windows::Media::SpeechSynthesis;
using namespace ABI::Windows::Storage::Streams;

namespace {

// The thread in WinRT's multithreaded apartment while it lives.
struct Apartment {
  HRESULT result = RoInitialize(RO_INIT_MULTITHREADED);
  ~Apartment() {
    if (SUCCEEDED(result)) RoUninitialize();
  }
};

struct Text {
  HSTRING value = nullptr;
  Text() = default;
  explicit Text(const wchar_t *text) {
    WindowsCreateString(text, static_cast<UINT32>(wcslen(text)), &value);
  }
  Text(const Text &) = delete;
  ~Text() { WindowsDeleteString(value); }
};

std::wstring wide(const char *text) {
  const int length = MultiByteToWideChar(CP_UTF8, 0, text, -1, nullptr, 0);
  if (length <= 1) return {};
  std::wstring result(static_cast<size_t>(length), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text, -1, &result[0], length);
  result.resize(static_cast<size_t>(length) - 1);
  return result;
}

// Whether a voice reads `language`, `fr` for `fr-FR` and `fr-CA`.
bool reads(IVoiceInformation *voice, const std::wstring &language) {
  Text tag;
  if (!voice || FAILED(voice->get_Language(&tag.value))) return false;
  const std::wstring name = WindowsGetStringRawBuffer(tag.value, nullptr);
  return name.size() >= language.size() &&
         _wcsnicmp(name.c_str(), language.c_str(), language.size()) == 0 &&
         (name.size() == language.size() || name[language.size()] == L'-');
}

// The user's own voice when it reads the language, the first installed that does otherwise.
ComPtr<IVoiceInformation> voice_for(const std::wstring &language) {
  ComPtr<IInstalledVoicesStatic> installed;
  const Text name(RuntimeClass_Windows_Media_SpeechSynthesis_SpeechSynthesizer);
  if (language.empty() ||
      FAILED(RoGetActivationFactory(
          name.value, __uuidof(IInstalledVoicesStatic),
          reinterpret_cast<void **>(installed.GetAddressOf())))) {
    return nullptr;
  }
  ComPtr<IVoiceInformation> voice;
  if (SUCCEEDED(installed->get_DefaultVoice(&voice)) && reads(voice.Get(), language)) return voice;
  ComPtr<IVectorView<VoiceInformation *>> voices;
  unsigned count = 0;
  if (FAILED(installed->get_AllVoices(&voices)) || FAILED(voices->get_Size(&count))) return nullptr;
  for (unsigned index = 0; index < count; index++) {
    ComPtr<IVoiceInformation> candidate;
    if (SUCCEEDED(voices->GetAt(index, &candidate)) && reads(candidate.Get(), language)) {
      return candidate;
    }
  }
  return nullptr;
}

// Waits for an operation of the system, a minute at most, then ten seconds for it to be given up:
// `is_left` when it is not even then.
HRESULT wait_for(IUnknown *operation, bool *is_left) {
  ComPtr<IAsyncInfo> information;
  HRESULT result = operation->QueryInterface(IID_PPV_ARGS(&information));
  AsyncStatus status = AsyncStatus::Started;
  for (int turn = 0; SUCCEEDED(result) && turn < 6000; turn++) {
    result = information->get_Status(&status);
    if (FAILED(result) || status != AsyncStatus::Started) break;
    Sleep(10);
  }
  if (FAILED(result)) return result;
  if (status == AsyncStatus::Completed) return S_OK;
  information->Cancel();
  for (int turn = 0; status == AsyncStatus::Started && turn < 1000; turn++) {
    Sleep(10);
    if (FAILED(information->get_Status(&status))) break;
  }
  *is_left = status == AsyncStatus::Started;
  return E_FAIL;
}

// One synthesis at a time in the process (#834). Windows' engine registers its telemetry as it starts
// to speak (`MSTTSEngine_OneCore!CTTSEngine::LocalSpeak`), and ends the whole process, 0xC0000409,
// when another synthesis has it registered: a reading stopped goes on being made while the next
// one starts.
SRWLOCK speaking = SRWLOCK_INIT;
// A synthesis that would not end is still being made: none may start any more. Under `speaking`.
bool is_engine_busy = false;

struct Turn {
  Turn() { AcquireSRWLockExclusive(&speaking); }
  Turn(const Turn &) = delete;
  ~Turn() { ReleaseSRWLockExclusive(&speaking); }
};

// The synthesizer is let go of before it returns, thus within the caller's turn.
HRESULT synthesize(
    const std::wstring &text, IVoiceInformation *voice, uint8_t **bytes, size_t *count) {
  const Text name(RuntimeClass_Windows_Media_SpeechSynthesis_SpeechSynthesizer);
  const Text spoken(text.c_str());
  ComPtr<IInspectable> instance;
  ComPtr<ISpeechSynthesizer> synthesizer;
  ComPtr<IAsyncOperation<SpeechSynthesisStream *>> operation;
  ComPtr<ISpeechSynthesisStream> speech;
  ComPtr<IRandomAccessStream> random;
  ComPtr<IStream> stream;
  UINT64 size = 0;
  if (is_engine_busy) return E_FAIL;
  HRESULT result = RoActivateInstance(name.value, &instance);
  if (SUCCEEDED(result)) result = instance.As(&synthesizer);
  if (SUCCEEDED(result)) result = synthesizer->put_Voice(voice);
  if (SUCCEEDED(result)) {
    result = synthesizer->SynthesizeTextToStreamAsync(spoken.value, &operation);
  }
  if (SUCCEEDED(result)) result = wait_for(operation.Get(), &is_engine_busy);
  if (SUCCEEDED(result)) result = operation->GetResults(&speech);
  if (SUCCEEDED(result)) result = speech.As(&random);
  if (SUCCEEDED(result)) result = random->get_Size(&size);
  if (SUCCEEDED(result) && (size == 0 || size > (UINT64(1) << 30))) result = E_FAIL;
  if (SUCCEEDED(result)) {
    result = CreateStreamOverRandomAccessStream(random.Get(), IID_PPV_ARGS(&stream));
  }
  if (FAILED(result)) return result;
  uint8_t *data = static_cast<uint8_t *>(std::malloc(static_cast<size_t>(size)));
  if (!data) return E_OUTOFMEMORY;
  size_t filled = 0;
  while (filled < size) {
    ULONG read = 0;
    result = stream->Read(data + filled, static_cast<ULONG>(size - filled), &read);
    if (FAILED(result) || read == 0) break;
    filled += read;
  }
  if (filled < size) {
    std::free(data);
    return FAILED(result) ? result : E_FAIL;
  }
  *bytes = data;
  *count = filled;
  return S_OK;
}

}  // namespace

extern "C" bool polyvibe_speech_has_voice(const char *language) {
  const Apartment apartment;
  return voice_for(wide(language)) != nullptr;
}

extern "C" polyvibe_audio_status polyvibe_speech_synthesize(
    const char *text, const char *language, uint8_t **bytes, size_t *count) {
  *bytes = nullptr;
  *count = 0;
  const Apartment apartment;
  const ComPtr<IVoiceInformation> voice = voice_for(wide(language));
  if (!voice) return POLYVIBE_AUDIO_NO_VOICE;
  const Turn turn;
  return SUCCEEDED(synthesize(wide(text), voice.Get(), bytes, count)) ? POLYVIBE_AUDIO_READY
                                                                      : POLYVIBE_AUDIO_FAILED;
}

extern "C" void polyvibe_speech_free(uint8_t *bytes) { std::free(bytes); }

#endif
