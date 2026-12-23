#if defined(__linux__)

#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>

#include "CDesktopAudio.h"

// PulseAudio's simple interface, declared here as its headers do (pulse/simple.h, pulse/sample.h,
// pulse/def.h): its ABI has not changed since 2006. The library is on every desktop, served by
// PulseAudio or by PipeWire (pipewire-pulse), but Polyvibe must start on a machine without it.
typedef struct pa_simple pa_simple;
typedef struct {
  int format;
  uint32_t rate;
  uint8_t channels;
} pa_sample_spec;
typedef struct {
  uint32_t maxlength, tlength, prebuf, minreq, fragsize;
} pa_buffer_attr;
enum { PA_SAMPLE_FLOAT32LE = 5, PA_STREAM_RECORD = 2, PA_ERR_ACCESS = 1 };

typedef pa_simple *(*pa_simple_new_function)(
    const char *server, const char *name, int direction, const char *device,
    const char *stream_name, const pa_sample_spec *spec, const void *channel_map,
    const pa_buffer_attr *attributes, int *error);
typedef int (*pa_simple_read_function)(pa_simple *, void *data, size_t bytes, int *error);
typedef void (*pa_simple_free_function)(pa_simple *);

static struct {
  pa_simple_new_function open;
  pa_simple_read_function read;
  pa_simple_free_function close;
} pulse;
static pthread_once_t pulse_once = PTHREAD_ONCE_INIT;

static void load_pulse(void) {
  void *library = dlopen("libpulse-simple.so.0", RTLD_NOW | RTLD_LOCAL);
  if (!library) return;
  pulse.read = (pa_simple_read_function)dlsym(library, "pa_simple_read");
  pulse.close = (pa_simple_free_function)dlsym(library, "pa_simple_free");
  if (pulse.read && pulse.close) {
    pulse.open = (pa_simple_new_function)dlsym(library, "pa_simple_new");
  }
}

// A twentieth of a second.
enum { RATE = 16000, FRAGMENT = RATE / 20 };

static pa_simple *open_microphone(int *error) {
  pthread_once(&pulse_once, load_pulse);
  *error = 0;
  if (!pulse.open) return NULL;
  const pa_sample_spec spec = {PA_SAMPLE_FLOAT32LE, RATE, 1};
  const uint32_t server_default = (uint32_t)-1;
  const pa_buffer_attr attributes = {
      server_default, server_default, server_default, server_default, FRAGMENT * sizeof(float)};
  return pulse.open(
      NULL, "Polyvibe", PA_STREAM_RECORD, NULL, "Polyvibe", &spec, NULL, &attributes, error);
}

struct polyvibe_microphone {
  atomic_bool stopped;
  // Held by its thread and by whoever stops it: the last one frees it.
  atomic_int holders;
  void (*opened)(void *, polyvibe_audio_status);
  void (*heard)(void *, const float *, size_t);
  void (*release)(void *);
  void *context;
};

static void let_go(polyvibe_microphone *microphone) {
  if (atomic_fetch_sub(&microphone->holders, 1) == 1) free(microphone);
}

static void *record(void *argument) {
  polyvibe_microphone *microphone = argument;
  int error = 0;
  pa_simple *stream = open_microphone(&error);
  microphone->opened(
      microphone->context, stream                   ? POLYVIBE_AUDIO_READY
                           : error == PA_ERR_ACCESS ? POLYVIBE_AUDIO_DENIED
                                                    : POLYVIBE_AUDIO_MISSING);
  float samples[FRAGMENT];
  while (stream && !atomic_load(&microphone->stopped)) {
    if (pulse.read(stream, samples, sizeof samples, &error) < 0) break;
    if (atomic_load(&microphone->stopped)) break;
    microphone->heard(microphone->context, samples, FRAGMENT);
  }
  if (stream) pulse.close(stream);
  microphone->release(microphone->context);
  let_go(microphone);
  return NULL;
}

polyvibe_microphone *polyvibe_microphone_start(
    void (*opened)(void *, polyvibe_audio_status), void (*heard)(void *, const float *, size_t),
    void (*release)(void *), void *context) {
  polyvibe_microphone *microphone = calloc(1, sizeof *microphone);
  pthread_t thread;
  if (!microphone) {
    release(context);
    return NULL;
  }
  atomic_init(&microphone->stopped, false);
  atomic_init(&microphone->holders, 2);
  microphone->opened = opened;
  microphone->heard = heard;
  microphone->release = release;
  microphone->context = context;
  if (pthread_create(&thread, NULL, record, microphone) != 0) {
    free(microphone);
    release(context);
    return NULL;
  }
  pthread_detach(thread);
  return microphone;
}

void polyvibe_microphone_stop(polyvibe_microphone *microphone) {
  if (!microphone) return;
  atomic_store(&microphone->stopped, true);
  let_go(microphone);
}

#endif
