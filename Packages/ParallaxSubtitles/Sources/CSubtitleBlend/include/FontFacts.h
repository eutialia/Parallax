#pragma once
#include <stdbool.h>
#include <stdint.h>
typedef struct { uint32_t unitsPerEm; int32_t winAscent, winDescent; void *_Nullable coverage; } FontFacts;
/// The face of `family` in the file, by the name libass matches; false when it has none.
bool font_facts(const char *_Nonnull path, const char *_Nonnull family, FontFacts *_Nonnull out);
bool font_covers(const void *_Nullable coverage, uint32_t scalar);
