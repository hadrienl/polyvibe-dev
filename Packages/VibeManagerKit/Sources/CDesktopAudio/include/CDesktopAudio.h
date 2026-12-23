#pragma once

// The microphone and the speakers of Windows (WASAPI, waveOut) and Linux (PulseAudio, which
// PipeWire serves too), the system's voices on Windows (#511) and its audio decoders (#508). In C and
// C++: COM and WinRT interfaces, and libraries loaded only where they are.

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
  POLYVIBE_AUDIO_TOO_LONG = 6,
} polyvibe_audio_status;

typedef struct polyvibe_microphone polyvibe_microphone;

/// Opens the default microphone on a thread of its own. `opened` is called first, once, with whether
/// it could be; then `heard`, with what it hears: mono, 16 kHz, between -1 and 1. `release` is called
/// once, last, when nothing more will be: closed, never opened, or lost on the way. NULL when the
/// thread cannot start, `release` called and nothing else.
polyvibe_microphone *polyvibe_microphone_start(
    void (*opened)(void *context, polyvibe_audio_status status),
    void (*heard)(void *context, const float *samples, size_t count),
    void (*release)(void *context), void *context);

/// Closes it, without waiting: nothing more is heard, and its thread ends within a tenth of a second,
/// unless the sound server itself no longer answers. `microphone` is no longer to be used.
void polyvibe_microphone_stop(polyvibe_microphone *microphone);

#ifdef _WIN32
/// `text` read by the system's voice for `language` (ISO 639-1), as the bytes of a WAVE file, to give
/// back to `polyvibe_speech_free`. Both texts in UTF-8. Not to be called on the main thread.
polyvibe_audio_status polyvibe_speech_synthesize(
    const char *text, const char *language, uint8_t **bytes, size_t *count);
void polyvibe_speech_free(uint8_t *bytes);

/// Whether the system has a voice for `language`.
bool polyvibe_speech_has_voice(const char *language);
#endif

/// Plays 16-bit samples on the default output and returns once they are heard, or as soon as
/// `cancelled` says so.
polyvibe_audio_status polyvibe_speaker_play(
    const int16_t *samples, size_t count, uint32_t rate, uint16_t channels,
    bool (*cancelled)(void *context), void *context);

/// The samples of an audio file (#508), its channels brought to one, between -1 and 1, at the file's
/// own rate, to give back to `polyvibe_audio_free`: Media Foundation on Windows, GStreamer on Linux.
/// `POLYVIBE_AUDIO_TOO_LONG` past `longest` seconds, with the file's `duration`;
/// `POLYVIBE_AUDIO_MISSING` where the system has neither. `path` in UTF-8. Not to be called on the
/// main thread.
polyvibe_audio_status polyvibe_audio_decode(
    const char *path, double longest, float **samples, size_t *count, uint32_t *rate,
    double *duration);
void polyvibe_audio_free(float *samples);

#ifdef _WIN32
/// Plays the sound of the notifications in the user's sound scheme, without waiting for its end.
void polyvibe_system_alert(void);
#endif

#ifdef __cplusplus
}
#endif
