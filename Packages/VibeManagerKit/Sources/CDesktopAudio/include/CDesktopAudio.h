#pragma once

// The microphone of Windows (WASAPI) and Linux (PulseAudio, which PipeWire serves too), and on
// Windows the system's voices and the speakers (#511). In C and C++: COM and WinRT interfaces, and
// a library loaded only where it is.

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
  POLYVIBE_AUDIO_READY = 0,
  /// The system, or its sound server, refuses the microphone to the application.
  POLYVIBE_AUDIO_DENIED = 1,
  /// No device, or no sound server.
  POLYVIBE_AUDIO_MISSING = 2,
  POLYVIBE_AUDIO_FAILED = 3,
  /// No voice installed for the language.
  POLYVIBE_AUDIO_NO_VOICE = 4,
  POLYVIBE_AUDIO_CANCELLED = 5,
} polyvibe_audio_status;

/// Whether the default microphone can be opened: opened, then closed at once, nothing recorded.
/// Waits for the system: not to be called on the main thread.
polyvibe_audio_status polyvibe_microphone_probe(void);

typedef struct polyvibe_microphone polyvibe_microphone;

/// Opens the default microphone on a thread of its own, which gives `heard` what it hears: mono, 16
/// kHz, between -1 and 1. `release` is called once, last, when nothing more will be. NULL when the
/// thread cannot start, `release` called.
polyvibe_microphone *polyvibe_microphone_start(
    void (*heard)(void *context, const float *samples, size_t count),
    void (*release)(void *context), void *context);

/// Closes it, without waiting: its thread ends within a tenth of a second. `microphone` is no longer
/// to be used.
void polyvibe_microphone_stop(polyvibe_microphone *microphone);

#ifdef _WIN32
/// `text` read by the system's voice for `language` (ISO 639-1), as the bytes of a WAVE file, to give
/// back to `polyvibe_speech_free`. Both texts in UTF-8. Not to be called on the main thread.
polyvibe_audio_status polyvibe_speech_synthesize(
    const char *text, const char *language, uint8_t **bytes, size_t *count);
void polyvibe_speech_free(uint8_t *bytes);

/// Whether the system has a voice for `language`.
bool polyvibe_speech_has_voice(const char *language);

/// Plays 16-bit samples on the default output and returns once they are heard, or as soon as
/// `cancelled` says so.
polyvibe_audio_status polyvibe_speaker_play(
    const int16_t *samples, size_t count, uint32_t rate, uint16_t channels,
    bool (*cancelled)(void *context), void *context);
#endif

#ifdef __cplusplus
}
#endif
