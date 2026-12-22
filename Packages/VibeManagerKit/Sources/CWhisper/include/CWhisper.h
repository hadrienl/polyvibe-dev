#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Whisper, through whisper.cpp (#511). One model, used by one thread at a time.
typedef struct polyvibe_whisper polyvibe_whisper;

/// Whether this processor runs the code whisper.cpp is compiled to: AVX2, FMA, F16C and BMI2 on
/// x86-64, which every one has had since 2013 (Intel) and 2015 (AMD) but for the cheapest. Asked
/// before anything else here is called.
bool polyvibe_whisper_is_supported(void);

/// Loads the model at `path`, in UTF-8; NULL when it cannot be read.
polyvibe_whisper *polyvibe_whisper_open(const char *path);

/// What is said in `samples`: mono, 16 kHz, between -1 and 1. `language` is a Whisper code, NULL to
/// tell it from what is heard. `prompt` guides the spelling: its last `prompt_limit` tokens are
/// read. Given up on after `limit` seconds. The text, in UTF-8, to give back to
/// `polyvibe_whisper_free_text`; NULL on a failure.
char *polyvibe_whisper_transcribe(
    polyvibe_whisper *whisper, const float *samples, size_t count, const char *language,
    const char *prompt, int32_t prompt_limit, int32_t threads, double limit);

void polyvibe_whisper_free_text(char *text);
void polyvibe_whisper_close(polyvibe_whisper *whisper);

#ifdef __cplusplus
}
#endif
