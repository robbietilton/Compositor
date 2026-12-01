#include "AdjustPixelsHDR.h"
#include "DeepPixels.h"
#include <math.h>

void adjust_camera_raw_hdr_exposure(uint16_t *rgba, size_t stride, size_t width, size_t height, float stops) {
    float scale = powf(2, stops);
    for (size_t y = 0; y < height; ++y) {
        uint16_t *p = (uint16_t *)((uint8_t *)rgba + y * stride);
        for (size_t x = 0; x < width; ++x, p += 4) {
            float alpha = deep_half_float(p[3]);
            if (!(alpha > 0)) continue;
            for (int c = 0; c < 3; ++c) {
                float straight = deep_extended_linear(deep_half_float(p[c]) / alpha);
                float linear = straight * scale;
                p[c] = deep_float_half(deep_extended_encoded(linear) * alpha);
            }
        }
    }
}

void adjust_camera_raw_dehaze_hdr(uint16_t *rgba, size_t width, size_t height, size_t stride, double amount) {
    (void)rgba;
    (void)width;
    (void)height;
    (void)stride;
    (void)amount;
}