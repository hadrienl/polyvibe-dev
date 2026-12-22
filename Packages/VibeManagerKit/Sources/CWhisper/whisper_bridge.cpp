#include "CWhisper.h"

#include <chrono>
#include <climits>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "whisper.h"

#if defined(__x86_64__) || defined(_M_X64)
#include <cpuid.h>
#endif

struct polyvibe_whisper {
  whisper_context *context;
};

// whisper.cpp writes the model's details, and every loading, on the standard error.
static void ignore_log(ggml_log_level, const char *, void *) {}

bool polyvibe_whisper_is_supported(void) {
#if defined(__x86_64__) || defined(_M_X64)
  unsigned a = 0, b = 0, c = 0, d = 0;
  if (!__get_cpuid(1, &a, &b, &c, &d)) return false;
  const unsigned fma = 1u << 12, osxsave = 1u << 27, avx = 1u << 28, f16c = 1u << 29;
  const unsigned needed = fma | osxsave | avx | f16c;
  if ((c & needed) != needed) return false;
  // The system keeps the wide registers across a switch of thread.
  unsigned low = 0, high = 0;
  __asm__ volatile("xgetbv" : "=a"(low), "=d"(high) : "c"(0));
  if ((low & 6u) != 6u) return false;
  if (!__get_cpuid_count(7, 0, &a, &b, &c, &d)) return false;
  const unsigned avx2 = 1u << 5, bmi2 = 1u << 8;
  return (b & (avx2 | bmi2)) == (avx2 | bmi2);
#else
  return true;
#endif
}

polyvibe_whisper *polyvibe_whisper_open(const char *path) {
  try {
    whisper_log_set(ignore_log, nullptr);
    whisper_context_params parameters = whisper_context_default_params();
    parameters.use_gpu = false;
    whisper_context *context = whisper_init_from_file_with_params(path, parameters);
    if (context == nullptr) return nullptr;
    return new polyvibe_whisper{context};
  } catch (...) {
    return nullptr;
  }
}

char *polyvibe_whisper_transcribe(
    polyvibe_whisper *whisper, const float *samples, size_t count, const char *language,
    const char *prompt, int32_t prompt_limit, int32_t threads, double limit) {
  if (whisper == nullptr || count > INT_MAX) return nullptr;
  try {
    whisper_full_params parameters = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    parameters.n_threads = threads;
    parameters.language = language != nullptr ? language : "auto";
    parameters.no_context = true;
    parameters.suppress_nst = true;
    // Past thirty seconds, the timestamps say where the next window starts: at the end of a
    // sentence rather than in the middle of a word.
    parameters.no_timestamps = count <= size_t(30) * WHISPER_SAMPLE_RATE;
    // Asked between two computations: what nobody waits for any more does not hold up the next.
    using clock = std::chrono::steady_clock;
    clock::time_point end =
        clock::now() + std::chrono::duration_cast<clock::duration>(std::chrono::duration<double>(limit));
    parameters.abort_callback = [](void *data) {
      return clock::now() > *static_cast<clock::time_point *>(data);
    };
    parameters.abort_callback_user_data = &end;
    parameters.print_progress = false;
    parameters.print_realtime = false;
    parameters.print_special = false;
    parameters.print_timestamps = false;

    std::vector<whisper_token> tokens;
    if (prompt != nullptr && prompt[0] != '\0') {
      const std::string text = std::string(" ") + prompt;
      // A token is a byte at least.
      tokens.resize(text.size());
      const int length =
          whisper_tokenize(whisper->context, text.c_str(), tokens.data(), int(tokens.size()));
      tokens.resize(length > 0 ? size_t(length) : 0);
      if (tokens.size() > size_t(prompt_limit)) {
        tokens.erase(tokens.begin(), tokens.end() - prompt_limit);
      }
    }
    parameters.prompt_tokens = tokens.empty() ? nullptr : tokens.data();
    parameters.prompt_n_tokens = int(tokens.size());

    if (whisper_full(whisper->context, parameters, samples, int(count)) != 0) return nullptr;
    std::string text;
    const int segments = whisper_full_n_segments(whisper->context);
    for (int index = 0; index < segments; index++) {
      text += whisper_full_get_segment_text(whisper->context, index);
    }
    char *copy = static_cast<char *>(std::malloc(text.size() + 1));
    if (copy != nullptr) std::memcpy(copy, text.c_str(), text.size() + 1);
    return copy;
  } catch (...) {
    return nullptr;
  }
}

void polyvibe_whisper_free_text(char *text) { std::free(text); }

void polyvibe_whisper_close(polyvibe_whisper *whisper) {
  if (whisper == nullptr) return;
  whisper_free(whisper->context);
  delete whisper;
}
