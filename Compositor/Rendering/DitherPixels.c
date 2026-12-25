#include "DitherPixels.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <dispatch/dispatch.h>

static inline float clamp01(float v) { return v < 0 ? 0 : v > 1 ? 1 : v; }

// Runs `body` over `count` items split into a few runs per core, each a (start, end) range, all at once.
static void in_bands(size_t count, void (^body)(size_t start, size_t end)) {
    size_t bands = count < 64 ? 1 : 32, size = (count + bands - 1) / bands;
    dispatch_apply(bands, DISPATCH_APPLY_AUTO, ^(size_t band) {
        size_t start = band * size, end = start + size < count ? start + size : count;
        if (start < end) body(start, end);
    });
}

// Density darkens (positive) or lightens as a gamma, so black and white stay put; contrast pivots on mid gray.
static inline float adjust_tone(float v, float gamma, float contrast) {
    v = powf(clamp01(v), gamma);
    return clamp01((v - 0.5f) * contrast + 0.5f);
}

// One error-diffusion kernel: neighbors to the right on this row and below, with their weights over `divisor`.
typedef struct { int dx, dy, weight; } Tap;
typedef struct { const Tap *taps; int count; float divisor; } Kernel;

static const Tap atkinson[] = { {1,0,1}, {2,0,1}, {-1,1,1}, {0,1,1}, {1,1,1}, {0,2,1} };
static const Tap floyd[] = { {1,0,7}, {-1,1,3}, {0,1,5}, {1,1,1} };

// Atkinson passes on only six eighths of the error, which is what gives the Mac's crisp, contrasty look.
static Kernel kernel_for(int style) {
    return style == DITHER_ATKINSON ? (Kernel){ atkinson, 6, 8 } : (Kernel){ floyd, 4, 16 };
}

static inline float quantize(float v, int levels) {
    float steps = (float)(levels - 1);
    return roundf(clamp01(v) * steps) / steps;
}

// Diffuses each plane in serpentine order, so the error's drift doesn't streak to one side.
static void diffuse(float *plane, const uint8_t *alpha, size_t width, size_t height, const DitherParams *p) {
    Kernel k = kernel_for(p->style);
    for (size_t y = 0; y < height; ++y) {
        int reverse = (int)(y & 1);
        for (size_t i = 0; i < width; ++i) {
            size_t x = reverse ? width - 1 - i : i;
            size_t at = y * width + x;
            if (!alpha[at]) continue;
            float old = plane[at], q = quantize(old, p->levels);
            plane[at] = q;
            float error = (old - q) * p->diffusion / k.divisor;
            for (int t = 0; t < k.count; ++t) {
                long nx = (long)x + (reverse ? -k.taps[t].dx : k.taps[t].dx), ny = (long)y + k.taps[t].dy;
                if (nx < 0 || nx >= (long)width || ny >= (long)height) continue;
                plane[(size_t)ny * width + (size_t)nx] += error * (float)k.taps[t].weight;
            }
        }
    }
}

static const uint8_t bayer8[64] = {
     0, 32,  8, 40,  2, 34, 10, 42, 48, 16, 56, 24, 50, 18, 58, 26,
    12, 44,  4, 36, 14, 46,  6, 38, 60, 28, 52, 20, 62, 30, 54, 22,
     3, 35, 11, 43,  1, 33,  9, 41, 51, 19, 59, 27, 49, 17, 57, 25,
    15, 47,  7, 39, 13, 45,  5, 37, 63, 31, 55, 23, 61, 29, 53, 21,
};

// The ordered threshold for a pixel, in [0, 1). Smaller Bayer matrices are the top-left corners of the 8 × 8 one,
// rescaled, which is how the recursive construction nests them.
static inline float ordered_threshold(int style, size_t x, size_t y) {
    switch (style) {
    case DITHER_BAYER_2: { static const uint8_t m[4] = { 0, 2, 3, 1 }; return ((float)m[(y & 1) * 2 + (x & 1)] + 0.5f) / 4; }
    case DITHER_BAYER_4: {
        static const uint8_t m[16] = { 0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5 };
        return ((float)m[(y & 3) * 4 + (x & 3)] + 0.5f) / 16;
    }
    default: return ((float)bayer8[(y & 7) * 8 + (x & 7)] + 0.5f) / 64;
    }
}

static inline float ordered(float v, float threshold, int levels) {
    float steps = (float)(levels - 1);
    float q = floorf(clamp01(v) * steps + threshold);
    return (q > steps ? steps : q) / steps;
}

// How much of a halftone cell a point must be covered by before it's marked, for each screen shape. `u` and `v`
// run from −0.5 to 0.5 across the cell; the shapes grow from its middle as coverage rises.
static inline float spot(int style, float u, float v) {
    float au = fabsf(u), av = fabsf(v);
    switch (style) {
    case DITHER_DOTS: return 3.14159265f * (u * u + v * v);
    case DITHER_LINES: return av * 2;
    default: return au + av;
    }
}

// Old Mac fill patterns, 8 × 8, one byte per row with the leftmost pixel in the top bit, from sparsest to fullest.
static const uint8_t patterns[][8] = {
    { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
    { 0x80, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00 },
    { 0x88, 0x00, 0x22, 0x00, 0x88, 0x00, 0x22, 0x00 },
    { 0x80, 0x40, 0x20, 0x10, 0x08, 0x04, 0x02, 0x01 },
    { 0x88, 0x22, 0x88, 0x22, 0x88, 0x22, 0x88, 0x22 },
    { 0x00, 0xFF, 0x00, 0x00, 0x00, 0xFF, 0x00, 0x00 },
    { 0x11, 0x22, 0x44, 0x88, 0x11, 0x22, 0x44, 0x88 },
    { 0xAA, 0x00, 0xAA, 0x00, 0xAA, 0x00, 0xAA, 0x00 },
    { 0x88, 0x55, 0x22, 0x55, 0x88, 0x55, 0x22, 0x55 },
    { 0xFF, 0x80, 0x80, 0x80, 0xFF, 0x08, 0x08, 0x08 },
    { 0xAA, 0x55, 0xAA, 0x55, 0xAA, 0x55, 0xAA, 0x55 },
    { 0x81, 0x42, 0x24, 0x18, 0x18, 0x24, 0x42, 0x81 },
    { 0x77, 0xAA, 0xDD, 0xAA, 0x77, 0xAA, 0xDD, 0xAA },
    { 0xEE, 0xDD, 0xBB, 0x77, 0xEE, 0xDD, 0xBB, 0x77 },
    { 0x77, 0xFF, 0xDD, 0xFF, 0x77, 0xFF, 0xDD, 0xFF },
    { 0x7F, 0xFF, 0xFF, 0xFF, 0xF7, 0xFF, 0xFF, 0xFF },
    { 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF },
};
static const int patternCount = (int)(sizeof patterns / sizeof patterns[0]);

static inline void write_pixel(uint8_t *px, float r, float g, float b) {
    float a = (float)px[3] / 255.0f;
    px[0] = (uint8_t)lroundf(clamp01(r) * a * 255.0f);
    px[1] = (uint8_t)lroundf(clamp01(g) * a * 255.0f);
    px[2] = (uint8_t)lroundf(clamp01(b) * a * 255.0f);
}

int dither_apply(uint8_t *rgba, size_t width, size_t height, size_t stride, const DitherParams *p) {
    size_t count = width * height;
    if (!count) return 1;
    int planes = p->originalColors ? 3 : 1;
    float *tone = malloc(count * sizeof(float) * (size_t)planes);
    uint8_t *alpha = malloc(count);
    // The image's own colors, unadjusted: halftone dots and glyphs take them in Original mode.
    float *source = p->originalColors ? malloc(count * sizeof(float) * 3) : NULL;
    if (!tone || !alpha || (p->originalColors && !source)) { free(tone); free(alpha); free(source); return 0; }

    float gamma = exp2f(p->density * 1.5f);
    float contrast = p->contrast >= 0 ? 1.0f / (1.0f - 0.95f * p->contrast) : 1.0f + p->contrast;
    in_bands(height, ^(size_t first, size_t last) {
        for (size_t y = first; y < last; ++y) {
            const uint8_t *row = rgba + y * stride;
            for (size_t x = 0; x < width; ++x) {
                const uint8_t *px = row + x * 4;
                size_t at = y * width + x;
                alpha[at] = px[3];
                float r = 0, g = 0, b = 0;
                if (px[3]) {
                    float scale = 1.0f / (float)px[3];
                    r = px[0] * scale; g = px[1] * scale; b = px[2] * scale;
                }
                if (p->originalColors) {
                    tone[at] = adjust_tone(r, gamma, contrast);
                    tone[count + at] = adjust_tone(g, gamma, contrast);
                    tone[2 * count + at] = adjust_tone(b, gamma, contrast);
                    source[at * 3] = r; source[at * 3 + 1] = g; source[at * 3 + 2] = b;
                } else {
                    tone[at] = adjust_tone(0.2126f * r + 0.7152f * g + 0.0722f * b, gamma, contrast);
                }
            }
        }
    });

    float dark[3] = { p->dark[0] / 255.0f, p->dark[1] / 255.0f, p->dark[2] / 255.0f };
    float light[3] = { p->light[0] / 255.0f, p->light[1] / 255.0f, p->light[2] / 255.0f };
    int style = p->style;
    int levels = p->levels < 2 ? 2 : p->levels > 16 ? 16 : p->levels;

    if (style <= DITHER_BAYER_8) {
        // Diffusion and ordered dithering: each plane is quantized to `levels` tones, then mapped to colors.
        if (style <= DITHER_FLOYD_STEINBERG) {
            DitherParams local = *p;
            local.levels = levels;
            for (int c = 0; c < planes; ++c) diffuse(tone + (size_t)c * count, alpha, width, height, &local);
        } else {
            for (int c = 0; c < planes; ++c) {
                float *plane = tone + (size_t)c * count;
                for (size_t y = 0; y < height; ++y)
                    for (size_t x = 0; x < width; ++x) {
                        size_t at = y * width + x;
                        if (alpha[at]) plane[at] = ordered(plane[at], ordered_threshold(style, x, y), levels);
                    }
            }
        }
        for (size_t y = 0; y < height; ++y) {
            uint8_t *row = rgba + y * stride;
            for (size_t x = 0; x < width; ++x) {
                size_t at = y * width + x;
                if (!alpha[at]) continue;
                if (p->originalColors) {
                    write_pixel(row + x * 4, tone[at], tone[count + at], tone[2 * count + at]);
                } else {
                    float t = tone[at];
                    write_pixel(row + x * 4, dark[0] + (light[0] - dark[0]) * t, dark[1] + (light[1] - dark[1]) * t,
                                dark[2] + (light[2] - dark[2]) * t);
                }
            }
        }
    } else {
        // Marks (halftone shapes, patterns, glyphs) cover as much of each spot as the tone calls for. On light, they
        // stand for darkness and are drawn in the dark color; light on dark, the reverse.
        float *marks = p->originalColors ? malloc(count * sizeof(float)) : tone;
        if (!marks) { free(tone); free(alpha); free(source); return 0; }
        if (p->originalColors)
            for (size_t i = 0; i < count; ++i)
                marks[i] = 0.2126f * tone[i] + 0.7152f * tone[count + i] + 0.0722f * tone[2 * count + i];
        int cell = p->cell < 2 ? 2 : p->cell;
        float cosA = cosf(p->angle), sinA = sinf(p->angle);
        float *ink = p->lightOnDark ? light : dark, *paper = p->lightOnDark ? dark : light;
        // Glyphs: each cell shares one, picked from the cell's average tone, worked out once per cell.
        size_t gw = (size_t)(p->glyphWidth < 1 ? 1 : p->glyphWidth), gh = (size_t)(p->glyphHeight < 1 ? 1 : p->glyphHeight);
        size_t columns = (width + gw - 1) / gw, cellRows = (height + gh - 1) / gh;
        int *picked = NULL;
        if (style == DITHER_GLYPHS && p->glyphCount > 0) {
            picked = malloc(columns * cellRows * sizeof(int));
            if (!picked) { if (marks != tone) free(marks); free(tone); free(alpha); free(source); return 0; }
            for (size_t row = 0; row < cellRows; ++row)
                for (size_t column = 0; column < columns; ++column) {
                    float sum = 0; int n = 0;
                    for (size_t yy = row * gh; yy < (row + 1) * gh && yy < height; ++yy)
                        for (size_t xx = column * gw; xx < (column + 1) * gw && xx < width; ++xx) {
                            size_t i = yy * width + xx;
                            if (alpha[i]) { sum += marks[i]; ++n; }
                        }
                    float t = n ? sum / (float)n : 1;
                    float wanted = (p->lightOnDark ? t : 1 - t) * p->glyphCoverage[p->glyphCount - 1];
                    int best = 0;
                    float bestDistance = 2;
                    for (int g = 0; g < p->glyphCount; ++g) {
                        float d = fabsf(p->glyphCoverage[g] - wanted);
                        if (d < bestDistance) { bestDistance = d; best = g; }
                    }
                    picked[row * columns + column] = best;
                }
        }
        // Original colors: marks take the pixel's own color, on black (light on dark) or white.
        float paperOriginal = p->lightOnDark ? 0.0f : 1.0f;
        for (size_t y = 0; y < height; ++y) {
            uint8_t *row = rgba + y * stride;
            for (size_t x = 0; x < width; ++x) {
                size_t at = y * width + x;
                if (!alpha[at]) continue;
                float amount;
                if (picked) {
                    int glyph = picked[(y / gh) * columns + x / gw];
                    amount = p->glyphs[(size_t)glyph * gw * gh + (y % gh) * gw + x % gw] / 255.0f;
                } else if (style == DITHER_PATTERNS) {
                    float t = marks[at];
                    float coverage = p->lightOnDark ? t : 1 - t;
                    int index = (int)lroundf(coverage * (float)(patternCount - 1));
                    amount = (patterns[index][y & 7] >> (7 - (x & 7))) & 1;
                } else {
                    float fx = (float)x + 0.5f, fy = (float)y + 0.5f;
                    float u = (fx * cosA + fy * sinA) / (float)cell, v = (-fx * sinA + fy * cosA) / (float)cell;
                    u -= floorf(u) + 0.5f; v -= floorf(v) + 0.5f;
                    float t = marks[at];
                    amount = (p->lightOnDark ? t : 1 - t) > spot(style, u, v) ? 1 : 0;
                }
                if (p->originalColors) {
                    const float *s = source + at * 3;
                    write_pixel(row + x * 4, paperOriginal + (s[0] - paperOriginal) * amount,
                                paperOriginal + (s[1] - paperOriginal) * amount, paperOriginal + (s[2] - paperOriginal) * amount);
                } else {
                    write_pixel(row + x * 4, paper[0] + (ink[0] - paper[0]) * amount, paper[1] + (ink[1] - paper[1]) * amount,
                                paper[2] + (ink[2] - paper[2]) * amount);
                }
            }
        }
        free(picked);
        if (marks != tone) free(marks);
    }
    free(tone); free(alpha); free(source);
    return 1;
}

void dither_dots(uint8_t *rgba, size_t width, size_t height, size_t stride, int block, const uint8_t *gap) {
    if (block < 2) return;
    float radius = (float)block * 0.42f, middle = (float)block / 2;
    for (size_t y = 0; y < height; ++y) {
        uint8_t *row = rgba + y * stride;
        float dy = (float)(y % (size_t)block) + 0.5f - middle;
        for (size_t x = 0; x < width; ++x) {
            uint8_t *px = row + x * 4;
            if (!px[3]) continue;
            float dx = (float)(x % (size_t)block) + 0.5f - middle;
            float cover = clamp01(radius - sqrtf(dx * dx + dy * dy) + 0.5f);
            if (cover >= 1) continue;
            for (int c = 0; c < 3; ++c)
                px[c] = (uint8_t)lroundf((float)px[c] * cover + (float)gap[c] * (float)px[3] / 255.0f * (1 - cover));
        }
    }
}

void dither_glow(uint8_t *rgba, const uint8_t *glow, size_t width, size_t height, size_t stride, float amount) {
    in_bands(height, ^(size_t first, size_t last) {
        for (size_t y = first; y < last; ++y) {
            uint8_t *row = rgba + y * stride;
            const uint8_t *light = glow + y * stride;
            for (size_t x = 0; x < width * 4; x += 4) {
                float a = row[x + 3];
                for (int c = 0; c < 3; ++c) {
                    // The light eases in as the pixel nears full brightness rather than clipping there, so where the
                    // picture is bright the gaps between lines glow without filling up to the lines.
                    float v = row[x + c], added = (float)light[x + c] * amount * a / 255.0f, room = (a - v) * 0.7f;
                    if (room > 0) v += room * (1 - expf(-added / room));
                    row[x + c] = (uint8_t)lroundf(v > a ? a : v);
                }
            }
        }
    });
}

// A fixed pseudo-random value in [0, 1) for each pixel and draw.
static inline float hash_noise(size_t x, size_t y, uint32_t draw) {
    uint32_t h = (uint32_t)x * 0x9E3779B1u ^ (uint32_t)y * 0x85EBCA77u ^ draw * 0xC2B2AE3Du;
    h ^= h >> 15; h *= 0x2C1B3C6Du; h ^= h >> 12; h *= 0x297A2D39u; h ^= h >> 15;
    return (float)(h >> 8) / (float)(1u << 24);
}

// Shift one plate along a row, reading ahead of the write so no second image is needed.
// Where the shifted pixels are clear, use the original color under the plate.
static void shift_plate(uint8_t *row, size_t width, int channel, float distance) {
    size_t steps = (size_t)distance;
    float fraction = distance - (float)steps;
    for (size_t i = 0; i < width; ++i) {
        size_t x = channel == 0 ? i : width - 1 - i;
        uint8_t *px = row + 4 * x;
        if (!px[3]) continue;
        size_t near = i + steps < width ? i + steps : width - 1;
        size_t far = near + 1 < width ? near + 1 : near;
        const uint8_t *a = row + 4 * (channel == 0 ? near : width - 1 - near);
        const uint8_t *b = row + 4 * (channel == 0 ? far : width - 1 - far);
        float color = a[channel] + fraction * (b[channel] - a[channel]);
        float alpha = a[3] + fraction * (b[3] - a[3]);
        px[channel] = (uint8_t)lroundf((color * px[3] + px[channel] * (255 - alpha)) / 255);
    }
}

// A continuous threshold across each cell. Round dots grow into each other in the
// midtones, leaving round gaps in the highlights. Feather the contour by about a pixel.
static inline float print_screen(float u, float v, float tone, float spacing) {
    float x = fabsf(u - roundf(u)), y = fabsf(v - roundf(v));
    float threshold = x * x * (3 - 2 * x) + y * y * (3 - 2 * y);
    return clamp01(0.5f + (tone - threshold) * spacing * 0.65f);
}

// Small flecks of paper and occasional longer scratches with broken, tapered ends.
static void print_wear(uint8_t *rgba, size_t width, size_t height, size_t stride, float distress, uint32_t seed) {
    for (size_t y = 0; y < height; y += 16) {
        for (size_t x = 0; x < width; x += 16) {
            if (hash_noise(x, y, seed) >= distress) continue;
            float cx = (float)x + 16 * hash_noise(x, y, seed + 1);
            float cy = (float)y + 16 * hash_noise(x, y, seed + 2);
            float angle = 6.2831853f * hash_noise(x, y, seed + 3);
            float dx = cosf(angle), dy = sinf(angle);
            float length = hash_noise(x, y, seed + 4);
            int radius = 1 + (int)(18 * powf(length, 20));
            for (int i = -radius; i <= radius; ++i) {
                long sx = lroundf(cx + i * dx), sy = lroundf(cy + i * dy);
                if ((size_t)sx >= width || (size_t)sy >= height) continue;
                uint8_t *px = rgba + (size_t)sy * stride + (size_t)sx * 4;
                float wear = distress * (1 - (float)abs(i) / (radius + 1)) * hash_noise(sx, sy, seed + 5);
                for (int c = 0; c < 3; ++c) px[c] += (uint8_t)((px[3] - px[c]) * wear);
            }
        }
    }
}

void retro_print_apply(uint8_t *rgba, size_t width, size_t height, size_t stride, float spacing, float ink,
                       float grain, float separation, float distress, uint32_t seed) {
    // A 36° screen. Each plate carries its own dots with it when the registration shifts.
    const float cosine = cosf(36 * M_PI / 180) / spacing, sine = sinf(36 * M_PI / 180) / spacing;
    static const float black[3] = {0.075f, 0.021f, 0.036f}, paper[3] = {1.0f, 0.973f, 0.912f};
    static const float shadowDots[3] = {0.30f, 0.115f, 0.14f};
    in_bands(height, ^(size_t first, size_t last) {
        for (size_t y = first; y < last; ++y) {
            uint8_t *row = rgba + y * stride;
            if (separation > 0) {
                shift_plate(row, width, 0, separation);
                shift_plate(row, width, 2, separation);
            }
            if (ink == 0 && grain == 0) continue;
            for (size_t x = 0; x < width; ++x) {
                uint8_t *px = row + x * 4;
                if (!px[3]) continue;
                float inverse = 1.0f / px[3];
                float light = (0.25f * px[0] + 0.55f * px[1] + 0.20f * px[2]) * inverse;
                float mid = 4 * light * (1 - light);
                // Process inks have a narrower gamut than the display. Give the most vivid colors
                // a little of the other inks, keeping paper whites and neutral grays intact.
                float high = fmaxf(px[0], fmaxf(px[1], px[2])) * inverse;
                float low = fminf(px[0], fminf(px[1], px[2])) * inverse;
                float scatter = ink * light * (high - low) * (1 - high * high * high * high);
                float texture = grain * (0.085f + 0.69f * mid * mid);
                // Roughen the dot edges, especially where the ink is thickest.
                float jitter = grain * (3 - 2 * light) / spacing;
                float u = x * cosine + y * sine + (hash_noise(x, y, seed + 6) - 0.5f) * jitter;
                float v = y * cosine - x * sine + (hash_noise(x, y, seed + 7) - 0.5f) * jitter;
                for (int c = 0; c < 3; ++c) {
                    float color = px[c] * inverse;
                    color += scatter * (0.65f * light - color);
                    float dotGain = 0.75f * color * (1 - color);
                    float tone = color + ink * (black[c] * (1 - color) + (paper[c] - 1) * color - dotGain);
                    float strength = ink * (shadowDots[c] * (1 - mid) + 0.36f * mid);
                    float shift = (1 - c) * separation;
                    float screen = print_screen(u + shift * cosine, v - shift * sine, tone, spacing);
                    float noise = hash_noise(x, y, seed + c) + hash_noise(x, y, seed + c + 3) - 1;
                    float value = tone + strength * (screen - tone) + texture * noise;
                    px[c] = (uint8_t)lroundf(clamp01(value) * px[3]);
                }
            }
        }
    });
    if (distress > 0) print_wear(rgba, width, height, stride, distress, seed + 8);
}

void dither_quantize16(const uint16_t *wide, uint8_t *rgba, size_t width, size_t height, size_t stride) {
    in_bands(height, ^(size_t first, size_t last) {
        for (size_t y = first; y < last; ++y) {
            uint8_t *out = rgba + y * stride;
            const uint16_t *in = wide + y * width * 4;
            for (size_t x = 0; x < width; ++x) {
                const uint16_t *p = in + x * 4;
                long alpha = lroundf((float)p[3] * (255.0f / 65535.0f));
                for (uint32_t c = 0; c < 3; ++c) {
                    // Two uniform draws added: noise that's strongest at zero and gone past one step.
                    float value = (float)p[c] * (255.0f / 65535.0f) + hash_noise(x, y, c) + hash_noise(x, y, c + 3) - 1.0f;
                    long rounded = lroundf(value);
                    // Premultiplied: the noise mustn't lift a color past its own alpha.
                    out[x * 4 + c] = (uint8_t)(rounded < 0 ? 0 : rounded > alpha ? alpha : rounded);
                }
                out[x * 4 + 3] = (uint8_t)alpha;
            }
        }
    });
}

// Draws the lines over the scanned tones, a column at a time. Displaced, they're a landscape seen from the front, after
// the Rutt-Etra video synthesizer: each line is lifted (or, displaced the other way, lowered) by the picture's
// brightness smoothed into hills, and hides whatever lies behind it, so nearer lines wrap over the shapes rather than
// crossing the ones beyond. Nearest line first: the bottom one when lines rise, the top one when they fall.
static int draw_lines(uint8_t *rgba, size_t width, size_t height, size_t stride, const ScanlinesParams *p,
                       const float *scan, const uint8_t *alpha, size_t lines, size_t spacing) {
    int original = p->originalColors;
    size_t plane = lines * width;
    float *tone = malloc(plane * sizeof(float)), *lift = malloc(plane * sizeof(float)), *spread = malloc(plane * sizeof(float));
    if (!tone || !lift || !spread) { free(tone); free(lift); free(spread); return 0; }
    for (size_t at = 0; at < plane; ++at)
        tone[at] = original ? 0.2126f * scan[at] + 0.7152f * scan[plane + at] + 0.0722f * scan[2 * plane + at] : scan[at];
    // The height: brightness blurred along each line (three box passes, close to a Gaussian) and then across its
    // neighbors, so a face rises as one rounded hill instead of a staircase of the pixels under it.
    float smoothness = clamp01(p->smoothness);
    long radius = lroundf(smoothness * (float)spacing * 2);
    memcpy(lift, tone, plane * sizeof(float));
    if (radius > 0 && p->displace != 0) {
        __block int failed = 0;
        in_bands(lines, ^(size_t firstLine, size_t lastLine) {
            float *copy = malloc(width * sizeof(float));
            if (!copy) { failed = 1; return; }
            for (size_t line = firstLine; line < lastLine; ++line) {
                float *row = lift + line * width;
                for (int pass = 0; pass < 3; ++pass) {
                    memcpy(copy, row, width * sizeof(float));
                    float sum = 0;
                    for (long x = -radius; x <= radius; ++x) sum += copy[x < 0 ? 0 : x >= (long)width ? width - 1 : (size_t)x];
                    for (size_t x = 0; x < width; ++x) {
                        row[x] = sum / (float)(2 * radius + 1);
                        long out = (long)x - radius, in = (long)x + radius + 1;
                        sum += copy[in >= (long)width ? width - 1 : (size_t)in] - copy[out < 0 ? 0 : (size_t)out];
                    }
                }
            }
            free(copy);
        });
        if (failed) { free(tone); free(lift); free(spread); return 0; }
        long across = lroundf(smoothness * 2);
        for (long step = 0; step < across; ++step) {
            in_bands(lines, ^(size_t firstLine, size_t lastLine) {
                for (size_t line = firstLine; line < lastLine; ++line) {
                    const float *above = lift + (line ? line - 1 : 0) * width, *here = lift + line * width;
                    const float *below = lift + (line + 1 < lines ? line + 1 : line) * width;
                    for (size_t x = 0; x < width; ++x) spread[line * width + x] = (above[x] + 2 * here[x] + below[x]) / 4;
                }
            });
            memcpy(lift, spread, plane * sizeof(float));
        }
    }
    free(spread);

    float middle = (float)spacing / 2, dots = clamp01(p->dots), threshold = clamp01(p->threshold), displace = p->displace;
    float thickness = clamp01(p->thickness), blackLevel = clamp01(p->blackLevel);
    int rising = displace >= 0;
    float dark[3] = { p->dark[0] / 255.0f, p->dark[1] / 255.0f, p->dark[2] / 255.0f };
    float light[3] = { p->light[0] / 255.0f, p->light[1] / 255.0f, p->light[2] / 255.0f };
    if (original) dark[0] = dark[1] = dark[2] = 0;
    const float *screen = dark, *phosphor = light;
    __block int failed = 0;
    in_bands(width, ^(size_t first, size_t last) {
        float *cover = malloc(height * sizeof(float) * 4);
        if (!cover) { failed = 1; return; }
        float *color = cover + height;
        for (size_t x = first; x < last; ++x) {
            memset(cover, 0, height * sizeof(float));
            float along = fmodf((float)x + 0.5f, (float)spacing) - middle;
            // The edge of everything drawn so far in this column; lines further back show only beyond it.
            float horizon = rising ? INFINITY : -INFINITY;
            for (size_t step = 0; step < lines; ++step) {
                size_t line = rising ? lines - 1 - step : step;
                // Dots: darker than the Dots level, the line breaks into beads, one every line spacing, each lit in the
                // tone at its middle; just above it, into dashes that close up into the solid line.
                float beading = dots > 0 ? clamp01((dots - tone[line * width + x]) / 0.2f) : 0, across = along * beading;
                long centered = lroundf((float)x - across);
                size_t at = centered < 0 ? 0 : (size_t)centered >= width ? width - 1 : (size_t)centered;
                size_t i = line * width + at;
                float t = tone[i];
                float lit = threshold > 0 ? clamp01((t - threshold) / 0.04f) : 1;
                if (lit <= 0) continue;
                // Drawn between this column's height and the last's, so a steep climb never breaks the line.
                float base = (float)line * (float)spacing + middle;
                float here = base - displace * lift[i], before = at > 0 ? base - displace * lift[i - 1] : here;
                float lo = fminf(here, before), hi = fmaxf(here, before);
                // Black Level: the line's least brightness, so it still shows where the picture is black.
                float level = blackLevel + (1 - blackLevel) * t, c[3];
                for (int k = 0; k < 3; ++k)
                    c[k] = original ? blackLevel + (1 - blackLevel) * scan[(size_t)k * plane + i] : screen[k] + (phosphor[k] - screen[k]) * level;
                // Half the line's height: thinner where the picture is dim.
                float beam = middle * thickness * (0.29f + 0.71f * sqrtf(clamp01(level)));
                long top = (long)floorf(rising ? lo - beam - 1 : fmaxf(lo - beam - 1, horizon - 1));
                long bottom = (long)ceilf(rising ? fminf(hi + beam + 1, horizon + 1) : hi + beam + 1);
                if (top < 0) top = 0;
                if (bottom > (long)height) bottom = (long)height;
                for (long y = top; y < bottom; ++y) {
                    float yy = (float)y + 0.5f;
                    float off = yy < lo ? lo - yy : yy > hi ? yy - hi : 0;
                    float distance = sqrtf(off * off + across * across);
                    float hidden = rising ? clamp01(horizon - yy + 0.5f) : clamp01(yy - horizon + 0.5f);
                    float shown = clamp01(beam - distance + 0.5f) * lit * hidden;
                    if (shown > cover[y]) {
                        cover[y] = shown;
                        color[y * 3] = c[0]; color[y * 3 + 1] = c[1]; color[y * 3 + 2] = c[2];
                    }
                }
                if (lit > 0.5f) horizon = rising ? fminf(horizon, lo - beam) : fmaxf(horizon, hi + beam);
            }
            for (size_t y = 0; y < height; ++y) {
                if (!alpha[y * width + x]) continue;
                // The beam is driven brighter than the picture, making up for the dark screen between lines.
                float shown = cover[y];
                write_pixel(rgba + y * stride + x * 4, screen[0] + (color[y * 3] * 1.35f - screen[0]) * shown,
                            screen[1] + (color[y * 3 + 1] * 1.35f - screen[1]) * shown,
                            screen[2] + (color[y * 3 + 2] * 1.35f - screen[2]) * shown);
            }
        }
        free(cover);
    });
    free(tone); free(lift);
    return !failed;
}

int scanlines_apply(uint8_t *rgba, size_t width, size_t height, size_t stride, const ScanlinesParams *p) {
    size_t count = width * height;
    if (!count) return 1;
    size_t spacing = (size_t)(p->spacing < 2 ? 2 : p->spacing);
    size_t lines = (height + spacing - 1) / spacing;
    int planes = p->originalColors ? 3 : 1;
    float *tone = malloc(count * sizeof(float) * (size_t)planes);
    uint8_t *alpha = malloc(count);
    // Each line's tone along it: the average of the rows it covers, sampled where its wobble moves it from.
    float *scan = malloc(lines * width * sizeof(float) * (size_t)planes);
    if (!tone || !alpha || !scan) { free(tone); free(alpha); free(scan); return 0; }

    float gamma = exp2f(p->density * 1.5f);
    float contrast = p->contrast >= 0 ? 1.0f / (1.0f - 0.95f * p->contrast) : 1.0f + p->contrast;
    int original = p->originalColors;
    in_bands(height, ^(size_t first, size_t last) {
        for (size_t y = first; y < last; ++y) {
            const uint8_t *row = rgba + y * stride;
            for (size_t x = 0; x < width; ++x) {
                const uint8_t *px = row + x * 4;
                size_t at = y * width + x;
                alpha[at] = px[3];
                float r = 0, g = 0, b = 0;
                if (px[3]) { float scale = 1.0f / (float)px[3]; r = px[0] * scale; g = px[1] * scale; b = px[2] * scale; }
                if (original) {
                    tone[at] = adjust_tone(r, gamma, contrast);
                    tone[count + at] = adjust_tone(g, gamma, contrast);
                    tone[2 * count + at] = adjust_tone(b, gamma, contrast);
                } else {
                    tone[at] = adjust_tone(0.2126f * r + 0.7152f * g + 0.0722f * b, gamma, contrast);
                }
            }
        }
    });
    float wobble = p->wobble;
    in_bands(lines, ^(size_t firstLine, size_t lastLine) {
        for (size_t line = firstLine; line < lastLine; ++line) {
            size_t top = line * spacing, bottom = top + spacing < height ? top + spacing : height;
            // A slow wave down the screen with a quicker one over it, as a CRT's picture wavers when its sync drifts.
            float wave = sinf((float)line * 0.45f) * 0.7f + sinf((float)line * 1.7f + 1.3f) * 0.3f;
            long shift = lroundf(wobble * wave);
            for (size_t x = 0; x < width; ++x) {
                float sum[3] = { 0, 0, 0 }; int n = 0;
                long sx = (long)x - shift;
                if (sx >= 0 && sx < (long)width)
                    for (size_t y = top; y < bottom; ++y) {
                        size_t at = y * width + (size_t)sx;
                        if (!alpha[at]) continue;
                        for (int c = 0; c < planes; ++c) sum[c] += tone[(size_t)c * count + at];
                        ++n;
                    }
                for (int c = 0; c < planes; ++c) scan[((size_t)c * lines + line) * width + x] = n ? sum[c] / (float)n : 0;
            }
        }
    });

    int drawn = draw_lines(rgba, width, height, stride, p, scan, alpha, lines, spacing);
    free(tone); free(alpha); free(scan);
    if (!drawn) return 0;

    // Color split: red moved one way and blue the other, for colored fringes on the lines' edges.
    long split = lroundf(p->split);
    if (split > 0) {
        __block int failed = 0;
        in_bands(height, ^(size_t first, size_t last) {
            uint8_t *copy = malloc(width * 4);
            if (!copy) { failed = 1; return; }
            for (size_t y = first; y < last; ++y) {
                uint8_t *row = rgba + y * stride;
                memcpy(copy, row, width * 4);
                for (size_t x = 0; x < width; ++x) {
                    long from = (long)x - split, to = (long)x + split;
                    uint8_t a = row[x * 4 + 3];
                    uint8_t r = from >= 0 ? copy[from * 4] : 0, b = to < (long)width ? copy[to * 4 + 2] : 0;
                    row[x * 4] = r > a ? a : r;
                    row[x * 4 + 2] = b > a ? a : b;
                }
            }
            free(copy);
        });
        if (failed) return 0;
    }
    return 1;
}
