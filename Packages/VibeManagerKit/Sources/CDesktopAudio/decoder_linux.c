#if defined(__linux__)

#include <dlfcn.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "CDesktopAudio.h"

// GStreamer 1.x (#508), declared as its headers declare it and loaded when a sound is read:
// Polyvibe starts without it, and Ubuntu's desktop has it.
typedef struct Object Object;
enum { STATE_NULL = 1, STATE_PLAYING = 4, FORMAT_TIME = 3, MESSAGE_ERROR = 1 << 1 };
#define SECOND 1000000000ULL

static struct {
  int (*init)(int *argc, char ***argv, void **error);
  Object *(*parse)(const char *description, void **error);
  Object *(*child)(Object *bin, const char *name);
  int (*set_state)(Object *element, int state);
  Object *(*bus)(Object *element);
  Object *(*message)(Object *bus, uint64_t timeout, int types);
  int (*duration)(Object *element, int format, int64_t *duration);
  void (*unref)(void *object);
  void (*mini_unref)(Object *object);
  Object *(*buffer)(Object *sample);
  Object *(*caps)(Object *sample);
  Object *(*structure)(const Object *caps, unsigned index);
  int (*integer)(const Object *structure, const char *name, int *value);
  size_t (*size)(Object *buffer);
  size_t (*extract)(Object *buffer, size_t offset, void *destination, size_t size);
  Object *(*pull)(Object *sink, uint64_t timeout);
  int (*is_eos)(Object *sink);
  void (*set)(void *object, const char *name, ...);
  void (*clear_error)(void **error);
} gst;
static bool is_loaded;
static pthread_once_t gst_once = PTHREAD_ONCE_INIT;

static bool find(void *library, const char *name, void *function) {
  *(void **)function = library ? dlsym(library, name) : NULL;
  return *(void **)function != NULL;
}

static void load_gst(void) {
  void *core = dlopen("libgstreamer-1.0.so.0", RTLD_NOW | RTLD_LOCAL);
  void *app = dlopen("libgstapp-1.0.so.0", RTLD_NOW | RTLD_LOCAL);
  void *object = dlopen("libgobject-2.0.so.0", RTLD_NOW | RTLD_LOCAL);
  void *glib = dlopen("libglib-2.0.so.0", RTLD_NOW | RTLD_LOCAL);
  is_loaded =
      find(core, "gst_init_check", &gst.init) && find(core, "gst_parse_launch", &gst.parse) &&
      find(core, "gst_bin_get_by_name", &gst.child) &&
      find(core, "gst_element_set_state", &gst.set_state) &&
      find(core, "gst_element_get_bus", &gst.bus) &&
      find(core, "gst_bus_timed_pop_filtered", &gst.message) &&
      find(core, "gst_element_query_duration", &gst.duration) &&
      find(core, "gst_object_unref", &gst.unref) &&
      find(core, "gst_mini_object_unref", &gst.mini_unref) &&
      find(core, "gst_sample_get_buffer", &gst.buffer) &&
      find(core, "gst_sample_get_caps", &gst.caps) &&
      find(core, "gst_caps_get_structure", &gst.structure) &&
      find(core, "gst_structure_get_int", &gst.integer) &&
      find(core, "gst_buffer_get_size", &gst.size) &&
      find(core, "gst_buffer_extract", &gst.extract) &&
      find(app, "gst_app_sink_try_pull_sample", &gst.pull) &&
      find(app, "gst_app_sink_is_eos", &gst.is_eos) && find(object, "g_object_set", &gst.set) &&
      find(glib, "g_clear_error", &gst.clear_error) && gst.init(NULL, NULL, NULL);
}

typedef struct {
  float *samples;
  size_t count, capacity;
  int rate;
} Sound;

static bool append(Sound *sound, Object *sample) {
  Object *buffer = gst.buffer(sample);
  Object *caps = gst.caps(sample);
  if (!buffer || !caps) return true;
  int rate = 0;
  if (!gst.integer(gst.structure(caps, 0), "rate", &rate) || rate <= 0) return false;
  if (sound->rate && sound->rate != rate) return false;
  sound->rate = rate;
  const size_t added = gst.size(buffer) / sizeof(float);
  if (sound->count + added > sound->capacity) {
    const size_t capacity = 2 * (sound->count + added);
    float *grown = realloc(sound->samples, capacity * sizeof(float));
    if (!grown) return false;
    sound->samples = grown;
    sound->capacity = capacity;
  }
  gst.extract(buffer, 0, sound->samples + sound->count, added * sizeof(float));
  sound->count += added;
  return true;
}

static polyvibe_audio_status read_sound(
    Object *pipeline, Object *sink, double longest, Sound *sound, double *duration) {
  Object *bus = gst.bus(pipeline);
  polyvibe_audio_status status = POLYVIBE_AUDIO_FAILED;
  // A file that gives nothing for ten seconds is given up on.
  for (int idle = 0; idle < 100;) {
    Object *sample = gst.pull(sink, SECOND / 10);
    if (!sample) {
      if (gst.is_eos(sink)) {
        status = sound->count > 0 ? POLYVIBE_AUDIO_READY : POLYVIBE_AUDIO_FAILED;
        break;
      }
      // No decoder for it, or not a sound at all.
      Object *error = gst.message(bus, 0, MESSAGE_ERROR);
      if (error) {
        gst.mini_unref(error);
        break;
      }
      idle++;
      continue;
    }
    idle = 0;
    const bool is_read = append(sound, sample);
    gst.mini_unref(sample);
    if (!is_read) break;
    const double read = (double)sound->count / sound->rate;
    if (read > longest) {
      int64_t whole = 0;
      const bool is_known = gst.duration(pipeline, FORMAT_TIME, &whole) && whole > 0;
      *duration = is_known ? (double)whole / SECOND : read;
      status = POLYVIBE_AUDIO_TOO_LONG;
      break;
    }
  }
  gst.unref(bus);
  return status;
}

polyvibe_audio_status polyvibe_audio_decode(
    const char *path, double longest, float **samples, size_t *count, uint32_t *rate,
    double *duration) {
  pthread_once(&gst_once, load_gst);
  if (!is_loaded) return POLYVIBE_AUDIO_MISSING;
  void *error = NULL;
  Object *pipeline = gst.parse(
      "filesrc name=source ! decodebin ! audioconvert ! appsink name=sink sync=false "
      "max-buffers=16 caps=audio/x-raw,format=F32LE,channels=1,layout=interleaved",
      &error);
  if (error) gst.clear_error(&error);
  if (!pipeline) return POLYVIBE_AUDIO_MISSING;
  Object *source = gst.child(pipeline, "source");
  Object *sink = gst.child(pipeline, "sink");
  Sound sound = {0};
  polyvibe_audio_status status = POLYVIBE_AUDIO_MISSING;
  if (source && sink) {
    gst.set(source, "location", path, (void *)NULL);
    gst.set_state(pipeline, STATE_PLAYING);
    status = read_sound(pipeline, sink, longest, &sound, duration);
    gst.set_state(pipeline, STATE_NULL);
  }
  if (source) gst.unref(source);
  if (sink) gst.unref(sink);
  gst.unref(pipeline);
  if (status != POLYVIBE_AUDIO_READY) {
    free(sound.samples);
    return status;
  }
  *samples = sound.samples;
  *count = sound.count;
  *rate = (uint32_t)sound.rate;
  *duration = (double)sound.count / sound.rate;
  return status;
}

void polyvibe_audio_free(float *samples) { free(samples); }

#endif
