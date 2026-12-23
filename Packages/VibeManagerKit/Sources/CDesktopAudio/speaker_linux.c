#if defined(__linux__)

#include <dlfcn.h>
#include <pthread.h>

#include "CDesktopAudio.h"

// The output of PulseAudio's simple interface, declared and loaded as in microphone_linux.c.
typedef struct pa_simple pa_simple;
typedef struct {
  int format;
  uint32_t rate;
  uint8_t channels;
} pa_sample_spec;
typedef struct {
  uint32_t maxlength, tlength, prebuf, minreq, fragsize;
} pa_buffer_attr;
enum { PA_SAMPLE_S16LE = 3, PA_STREAM_PLAYBACK = 1 };

static struct {
  pa_simple *(*open)(
      const char *server, const char *name, int direction, const char *device,
      const char *stream_name, const pa_sample_spec *spec, const void *channel_map,
      const pa_buffer_attr *attributes, int *error);
  int (*write)(pa_simple *, const void *data, size_t bytes, int *error);
  int (*drain)(pa_simple *, int *error);
  int (*flush)(pa_simple *, int *error);
  void (*close)(pa_simple *);
} pulse;
static bool is_loaded;
static pthread_once_t pulse_once = PTHREAD_ONCE_INIT;

static void load_pulse(void) {
  void *library = dlopen("libpulse-simple.so.0", RTLD_NOW | RTLD_LOCAL);
  if (!library) return;
  *(void **)&pulse.open = dlsym(library, "pa_simple_new");
  *(void **)&pulse.write = dlsym(library, "pa_simple_write");
  *(void **)&pulse.drain = dlsym(library, "pa_simple_drain");
  *(void **)&pulse.flush = dlsym(library, "pa_simple_flush");
  *(void **)&pulse.close = dlsym(library, "pa_simple_free");
  is_loaded = pulse.open && pulse.write && pulse.drain && pulse.flush && pulse.close;
}

polyvibe_audio_status polyvibe_speaker_play(
    const int16_t *samples, size_t count, uint32_t rate, uint16_t channels,
    bool (*cancelled)(void *), void *context) {
  pthread_once(&pulse_once, load_pulse);
  if (!is_loaded) return POLYVIBE_AUDIO_MISSING;
  if (rate == 0 || channels == 0 || channels > 32) return POLYVIBE_AUDIO_FAILED;
  const pa_sample_spec spec = {PA_SAMPLE_S16LE, rate, (uint8_t)channels};
  // A twentieth of a second at a time, a fifth ahead: a voice stopped is silent at once.
  const size_t step = (size_t)(rate / 20 + 1) * channels;
  const uint32_t server_default = (uint32_t)-1;
  const pa_buffer_attr attributes = {
      server_default, (uint32_t)(4 * step * sizeof *samples), server_default,
      // Asked for more as soon as a step is played: a write never waits longer than that.
      (uint32_t)(step * sizeof *samples), server_default};
  int error = 0;
  pa_simple *stream = pulse.open(
      NULL, "Polyvibe", PA_STREAM_PLAYBACK, NULL, "Polyvibe", &spec, NULL, &attributes, &error);
  if (!stream) return POLYVIBE_AUDIO_MISSING;
  polyvibe_audio_status status = POLYVIBE_AUDIO_READY;
  for (size_t played = 0; played < count && status == POLYVIBE_AUDIO_READY;) {
    size_t length = count - played < step ? count - played : step;
    if (cancelled(context)) {
      status = POLYVIBE_AUDIO_CANCELLED;
    } else if (pulse.write(stream, samples + played, length * sizeof *samples, &error) < 0) {
      status = POLYVIBE_AUDIO_FAILED;
    }
    played += length;
  }
  if (status == POLYVIBE_AUDIO_READY && cancelled(context)) status = POLYVIBE_AUDIO_CANCELLED;
  if (status == POLYVIBE_AUDIO_READY && pulse.drain(stream, &error) < 0) {
    status = POLYVIBE_AUDIO_FAILED;
  }
  if (status == POLYVIBE_AUDIO_CANCELLED) pulse.flush(stream, &error);
  pulse.close(stream);
  return status;
}

#endif
