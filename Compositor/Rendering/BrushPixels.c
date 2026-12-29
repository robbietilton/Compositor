#include "BrushPixels.h"
#include <math.h>
#include <pthread.h>

void brush_alpha_bounds(const uint8_t *bytes, size_t width, size_t height, size_t stride, size_t bounds[4]) {
    size_t left = width, right = 0, top = height, bottom = 0;
    for (size_t y = 0; y < height; ++y) {
        const uint8_t *row = bytes + y * stride;
        size_t first = 0;
        while (first < width && row[first * 4 + 3] == 0) ++first;
        if (first == width) continue;
        size_t last = width;
        while (last > first && row[(last - 1) * 4 + 3] == 0) --last;
        if (first < left) left = first;
        if (last > right) right = last;
        if (y < top) top = y;
        bottom = y + 1;
    }
    bounds[0] = right ? left : 0;
    bounds[1] = right ? top : 0;
    bounds[2] = right;
    bounds[3] = bottom;
}

void layer_unpremultiply_opaque(uint8_t *rgba, size_t stride, size_t width, size_t height) {
    for (size_t y = 0; y < height; ++y) {
        uint8_t *p = rgba + y * stride;
        for (size_t x = 0; x < width; ++x, p += 4) {
            unsigned a = p[3];
            for (int c = 0; c < 3; ++c) {
                unsigned v = a ? (p[c] * 255u + a / 2) / a : 0;
                p[c] = v > 255 ? 255 : v;
            }
            p[3] = 255;
        }
    }
}
void layer_restore_alpha(uint8_t *rgba, size_t stride, const uint8_t *alpha, size_t alphaStride, size_t width, size_t height) {
    for (size_t y = 0; y < height; ++y) {
        uint8_t *p = rgba + y * stride;
        for (size_t x = 0; x < width; ++x, p += 4) {
            unsigned a = alpha[y * alphaStride + x];
            for (int c = 0; c < 3; ++c) p[c] = (p[c] * a + 127) / 255;
            p[3] = a;
        }
    }
}
void layer_extract_alpha(const uint8_t *rgba, size_t rgbaStride, uint8_t *gray, size_t grayStride, size_t width, size_t height) {
    for (size_t y = 0; y < height; ++y)
        for (size_t x = 0; x < width; ++x)
            gray[y * grayStride + x] = rgba[y * rgbaStride + x * 4 + 3];
}

static inline uint32_t brush_hash(int32_t x, int32_t y) {
    uint32_t h = (uint32_t)x * 0x8da6b343u ^ (uint32_t)y * 0xd8163841u;
    h ^= h >> 13;
    h *= 0x5bd1e995u;
    h ^= h >> 15;
    return h;
}

void brush_light_tones(const uint8_t *rgba, size_t stride, uint16_t *map, size_t width, size_t height) {
    for (size_t y = 0; y < height; ++y) {
        const uint8_t *p = rgba + y * stride;
        for (size_t x = 0; x < width; ++x, p += 4) {
            unsigned alpha = p[3], luma = 54 * p[0] + 183 * p[1] + 19 * p[2];
            if (alpha && alpha < 255) luma = luma * 255 / alpha;
            unsigned level = (luma + 128) >> 8;
            map[y * width + x] = (alpha << 8) | (level > 255 ? 255 : level);
        }
    }
}

void brush_light_paint(const uint8_t *coverage, size_t coverageStride, const uint16_t *map,
                       const uint16_t tones[256 * 4], const uint16_t transparent[256 * 4],
                       uint8_t *paint, size_t paintStride, size_t width, size_t height) {
    for (size_t y = 0; y < height; ++y) {
        const uint8_t *mask = coverage + y * coverageStride;
        uint8_t *row = paint + y * paintStride;
        for (size_t x = 0; x < width; ++x) {
            if (!mask[x]) continue; // The destination is a new, clear bitmap.
            unsigned sample = map[y * width + x], alpha = sample >> 8;
            const uint16_t *tone = tones + (sample & 255) * 4;
            const uint16_t *glow = transparent + mask[x] * 4;
            // Dither the fade, leaving solid tips uniform. One threshold for all channels keeps RGB <= alpha.
            unsigned bias = mask[x] == 255 ? 128 : brush_hash((int32_t)x, (int32_t)y) & 255;
            for (int c = 0; c < 4; ++c) {
                unsigned value = (tone[c] * mask[x] + 127) / 255;
                // At cutout edges blend continuously between lighting the artwork and painting into empty space.
                if (alpha != 255) value = (value * alpha + glow[c] * (255 - alpha) + 127) / 255;
                row[4 * x + c] = (value + bias) >> 8;
            }
        }
    }
}

// MARK: The Pencil

static inline float pencil_random(int32_t x, int32_t y) { return (float)(brush_hash(x, y) & 0xffffff) / 16777216.0f; }
static inline float pencil_ease(float t) { return t * t * (3 - 2 * t); }

static float pencil_noise(float x, float y) {
    int32_t ix = (int32_t)floorf(x), iy = (int32_t)floorf(y);
    float fx = pencil_ease(x - (float)ix), fy = pencil_ease(y - (float)iy);
    float a = pencil_random(ix, iy), b = pencil_random(ix + 1, iy);
    float c = pencil_random(ix, iy + 1), d = pencil_random(ix + 1, iy + 1);
    float top = a + (b - a) * fx, bottom = c + (d - c) * fx;
    return top + (bottom - top) * fy;
}

// Paper's tooth: a pixel's own speck, the grain a couple of pixels across, slightly longer one way as a paper's fibers
// lie, and a gentle unevenness over several, stretched so peaks and valleys are distinct.
void pencil_tooth(uint8_t *tooth, int32_t width, int32_t height, int32_t originX, int32_t originY) {
    for (int32_t row = 0; row < height; ++row) {
        for (int32_t column = 0; column < width; ++column) {
            int32_t x = originX + column, y = originY + row;
            float fine = pencil_random(x * 7 + 3, y * 13 + 5);
            float grain = pencil_noise((float)x / 1.9f + 17.3f, (float)y / 1.3f + 4.1f);
            float broad = pencil_noise((float)x / 7.0f + 91.7f, (float)y / 9.0f + 33.3f);
            float value = (0.22f * fine + 0.53f * grain + 0.25f * broad - 0.5f) * 2.4f + 0.5f;
            value = value < 0 ? 0 : value > 1 ? 1 : value;
            tooth[row * width + column] = (uint8_t)lroundf(value * 255);
        }
    }
}

// Every graphite level against every tooth height, worked out once.
static uint8_t pencil_table[256][256];
static pthread_once_t pencil_table_once = PTHREAD_ONCE_INIT;

static void pencil_make_table(void) {
    for (int laid = 0; laid < 256; ++laid) {
        for (int height = 0; height < 256; ++height) {
            float c = (float)laid / 255, threshold = 1 - (float)height / 255;
            // A peak takes graphite at the lightest touch; a valley only once enough has built up to reach it. Some
            // always shows between, as graphite smudges a little into the valleys.
            float t = (c - threshold + 0.2f) / 0.5f;
            t = t < 0 ? 0 : t > 1 ? 1 : t;
            float alpha = c * (0.42f + 0.58f * pencil_ease(t));
            // Graphite never quite covers the paper: pressed hard and gone over, it's a dark gray, not black.
            alpha *= 0.86f;
            pencil_table[laid][height] = (uint8_t)lroundf(alpha * 255);
        }
    }
}

void pencil_through_tooth(const uint8_t *coverage, size_t coverageStride, const uint8_t *tooth, uint8_t *out,
                          size_t outStride, int32_t width, int32_t height) {
    pthread_once(&pencil_table_once, pencil_make_table);
    for (int32_t row = 0; row < height; ++row) {
        const uint8_t *laid = coverage + (size_t)row * coverageStride;
        const uint8_t *peaks = tooth + (size_t)row * (size_t)width;
        uint8_t *shown = out + (size_t)row * outStride;
        for (int32_t column = 0; column < width; ++column) shown[column] = pencil_table[laid[column]][peaks[column]];
    }
}
