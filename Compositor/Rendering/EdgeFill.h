#ifndef EdgeFill_h
#define EdgeFill_h
#include <stddef.h>
#include <stdint.h>

// Try texture synthesis on rectangular margins. Zero leaves the caller free to use PatchMatch.
int edge_fill(uint8_t *rgba, size_t stride, const uint8_t *mask, size_t maskStride,
              const uint8_t *excluded, int w, int h, uint32_t seed);
#endif
