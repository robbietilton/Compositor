#ifndef ADJUST_PIXELS_HDR_H
#define ADJUST_PIXELS_HDR_H

#include <stddef.h>
#include <stdint.h>

/// Applies Camera Raw exposure on premultiplied half-float extended sRGB (same contract as `deep_hdr_exposure`).
void adjust_camera_raw_hdr_exposure(uint16_t *rgba, size_t stride, size_t width, size_t height, float stops);

void adjust_camera_raw_dehaze_hdr(uint16_t *rgba, size_t width, size_t height, size_t stride, double amount);

#endif