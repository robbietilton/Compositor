#include "CameraRawHDRGrade.h"
#include "AdjustPixels.h"
#include "DeepPixels.h"

#include <dispatch/dispatch.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

/// Independent rows. Pointwise stages do not share pixels, so banding them does not change results.
static void hdr_rows(size_t height, void (^body)(size_t first, size_t last)) {
    size_t bands = height < 64 ? 1 : 32, size = (height + bands - 1) / bands;
    dispatch_apply(bands, DISPATCH_APPLY_AUTO, ^(size_t band) {
        size_t first = band * size, last = first + size < height ? first + size : height;
        if (first < last) body(first, last);
    });
}

static void hdr_bands(size_t count, void (^body)(size_t first, size_t last)) {
    size_t bands = count < 64 ? 1 : 32, size = (count + bands - 1) / bands;
    dispatch_apply(bands, DISPATCH_APPLY_AUTO, ^(size_t band) {
        size_t first = band * size, last = first + size < count ? first + size : count;
        if (first < last) body(first, last);
    });
}

static const float kRec709[3] = {0.2126f, 0.7152f, 0.0722f};
static const float kFloorY = 1.0f / 8192.0f;
static const float kMixerCenters[CAMERA_RAW_HDR_MIXER_FAMILIES] = {
    0.0f,
    30.0f / 360.0f,
    60.0f / 360.0f,
    120.0f / 360.0f,
    180.0f / 360.0f,
    240.0f / 360.0f,
    270.0f / 360.0f,
    300.0f / 360.0f,
};

static inline float rec709(float r, float g, float b) {
    return kRec709[0] * r + kRec709[1] * g + kRec709[2] * b;
}

static inline float safe_alpha(float alpha) { return fmaxf(1e-8f, alpha); }

static inline void straight_rgb(const float *premul, float alpha, float *r, float *g, float *b) {
    float inv = 1.0f / safe_alpha(alpha);
    *r = premul[0] * inv;
    *g = premul[1] * inv;
    *b = premul[2] * inv;
}

static inline void write_premul(float *premul, float r, float g, float b, float alpha) {
    premul[0] = r * alpha;
    premul[1] = g * alpha;
    premul[2] = b * alpha;
    premul[3] = alpha;
}

static inline void mat3_apply_straight(const float m[9], float *r, float *g, float *b) {
    float nr = m[0] * *r + m[1] * *g + m[2] * *b;
    float ng = m[3] * *r + m[4] * *g + m[5] * *b;
    float nb = m[6] * *r + m[7] * *g + m[8] * *b;
    *r = nr;
    *g = ng;
    *b = nb;
}

static void scale_luminance(float *r, float *g, float *b, float target) {
    float y = rec709(*r, *g, *b);
    if (fabsf(target - y) < 1e-8f) return;
    if (y < 1e-8f) {
        if (target > y) *r = *g = *b = target;
        return;
    }
    float scale = target / y;
    *r *= scale;
    *g *= scale;
    *b *= scale;
}

static float lut_lerp(const float *lut, float encoded) {
    float scaled = encoded * 255.0f;
    if (scaled <= 0.0f) return lut[0];
    if (scaled >= 255.0f) return lut[255];
    int lo = (int)scaled;
    int hi = lo < 255 ? lo + 1 : 255;
    float t = scaled - (float)lo;
    return lut[lo] + (lut[hi] - lut[lo]) * t;
}

static void rgb_to_hsl(float r, float g, float b, float *h, float *s, float *l) {
    float maxc = fmaxf(r, fmaxf(g, b)), minc = fminf(r, fminf(g, b));
    *l = (maxc + minc) * 0.5f;
    float d = maxc - minc;
    if (d < 1e-6f) {
        *h = 0.0f;
        *s = 0.0f;
        return;
    }
    *s = d / (1.0f - fabsf(2.0f * *l - 1.0f));
    if (maxc == r) *h = fmodf((g - b) / d, 6.0f);
    else if (maxc == g) *h = (b - r) / d + 2.0f;
    else *h = (r - g) / d + 4.0f;
    *h /= 6.0f;
    if (*h < 0.0f) *h += 1.0f;
}

static float hue_to_rgb(float p, float q, float t) {
    if (t < 0.0f) t += 1.0f;
    if (t > 1.0f) t -= 1.0f;
    if (t < 1.0f / 6.0f) return p + (q - p) * 6.0f * t;
    if (t < 0.5f) return q;
    if (t < 2.0f / 3.0f) return p + (q - p) * (2.0f / 3.0f - t) * 6.0f;
    return p;
}

static void hsl_to_rgb(float h, float s, float l, float *r, float *g, float *b) {
    if (s <= 1e-6f) {
        *r = *g = *b = l;
        return;
    }
    float q = l < 0.5f ? l * (1.0f + s) : l + s - l * s;
    float p = 2.0f * l - q;
    *r = hue_to_rgb(p, q, h + 1.0f / 3.0f);
    *g = hue_to_rgb(p, q, h);
    *b = hue_to_rgb(p, q, h - 1.0f / 3.0f);
}

static float circular_distance(float a, float b) {
    float d = fabsf(a - b);
    return d > 0.5f ? 1.0f - d : d;
}

static float point_weight(float h, float s, float l, const float *point) {
    float hueHalf = point[6] > 0.01f ? point[6] : 0.01f;
    float satHalf = point[7] > 0.01f ? point[7] : 0.01f;
    float lumHalf = point[8] > 0.01f ? point[8] : 0.01f;
    float hueW = 1.0f - circular_distance(h, point[0]) / hueHalf;
    float satW = 1.0f - fabsf(s - point[1]) / satHalf;
    float lumW = 1.0f - fabsf(l - point[2]) / lumHalf;
    if (hueW < 0.0f || satW < 0.0f || lumW < 0.0f) return 0.0f;
    return hueW * satW * lumW;
}

static int box_mean_plane(const float *src, float *dst, size_t planeW, size_t planeH, int radius) {
    size_t count = planeW * planeH;
    float *temp = (float *)malloc(count * sizeof(float));
    if (!temp) return 0;
    hdr_rows(planeH, ^(size_t first, size_t last) {
        for (size_t y = first; y < last; ++y) {
            const float *row = src + y * planeW;
            double sum = 0.0;
            size_t lo = 0, hi = 0;
            for (size_t x = 0; x < planeW; ++x) {
                size_t wantLo = x > (size_t)radius ? x - radius : 0;
                size_t wantHi = x + (size_t)radius + 1 < planeW ? x + (size_t)radius + 1 : planeW;
                while (hi < wantHi) sum += row[hi++];
                while (lo < wantLo) sum -= row[lo++];
                temp[y * planeW + x] = (float)(sum / (double)(hi - lo));
            }
        }
    });
    hdr_bands(planeW, ^(size_t first, size_t last) {
        for (size_t x = first; x < last; ++x) {
            double sum = 0.0;
            size_t lo = 0, hi = 0;
            for (size_t y = 0; y < planeH; ++y) {
                size_t wantLo = y > (size_t)radius ? y - radius : 0;
                size_t wantHi = y + (size_t)radius + 1 < planeH ? y + (size_t)radius + 1 : planeH;
                while (hi < wantHi) sum += temp[hi++ * planeW + x];
                while (lo < wantLo) sum -= temp[lo++ * planeW + x];
                dst[y * planeW + x] = (float)(sum / (double)(hi - lo));
            }
        }
    });
    free(temp);
    return 1;
}

static void apply_chroma_scale(float *r, float *g, float *b, float amount) {
  if (fabsf(amount) < 1e-8f) return;
  float y = rec709(*r, *g, *b);
  float k = 1.0f + amount;
  *r = y + (*r - y) * k;
  *g = y + (*g - y) * k;
  *b = y + (*b - y) * k;
}

static void apply_vibrance(float *r, float *g, float *b, float vibrance) {
    if (fabsf(vibrance) < 1e-8f) return;
    float y = rec709(*r, *g, *b);
    float maxc = fmaxf(*r, fmaxf(*g, *b));
    float minc = fminf(*r, fminf(*g, *b));
    float chroma = maxc - minc;
    float factor = 1.0f + (vibrance / 100.0f) * (1.0f - chroma / fmaxf(y, 1e-6f));
    *r = y + (*r - y) * factor;
    *g = y + (*g - y) * factor;
    *b = y + (*b - y) * factor;
}

static void apply_refine_saturation(float *r, float *g, float *b, float refine, const float *toneLut) {
    if (fabsf(refine) < 1e-8f) return;
    float curvedR = *r, curvedG = *g, curvedB = *b;
    if (toneLut) {
        float er = deep_extended_encoded(*r), eg = deep_extended_encoded(*g), eb = deep_extended_encoded(*b);
        if (er >= 0.0f && er <= 1.0f) curvedR = deep_extended_linear(lut_lerp(toneLut, er));
        if (eg >= 0.0f && eg <= 1.0f) curvedG = deep_extended_linear(lut_lerp(toneLut, eg));
        if (eb >= 0.0f && eb <= 1.0f) curvedB = deep_extended_linear(lut_lerp(toneLut, eb));
    }
    if (refine < 0.0f) {
        float br = *r, bg = *g, bb = *b;
        float lum = rec709(*r, *g, *b);
        float tl = toneLut ? deep_extended_linear(lut_lerp(toneLut, deep_extended_encoded(lum))) : lum;
        scale_luminance(&br, &bg, &bb, tl);
        float k = -refine;
        *r = curvedR + (br - curvedR) * k;
        *g = curvedG + (bg - curvedG) * k;
        *b = curvedB + (bb - curvedB) * k;
    } else {
        float lum = rec709(curvedR, curvedG, curvedB);
        float factor = 1.0f + refine;
        *r = lum + (curvedR - lum) * factor;
        *g = lum + (curvedG - lum) * factor;
        *b = lum + (curvedB - lum) * factor;
    }
}

static float weighted_median_log2(const float *work, size_t width, size_t height, float *scratch) {
    enum { bins = 4096 };
    const float logMin = -16.0f, logMax = 16.0f;
    memset(scratch, 0, bins * sizeof(float));
    float total = 0.0f;
    for (size_t y = 0; y < height; ++y) {
        for (size_t x = 0; x < width; ++x) {
            const float *p = work + (y * width + x) * 4;
            float alpha = p[3];
            if (!(alpha > 0.0f)) continue;
            float r, g, b;
            straight_rgb(p, alpha, &r, &g, &b);
            float yLin = rec709(r, g, b);
            float logY = log2f(fmaxf(kFloorY, yLin));
            if (!isfinite(logY)) continue;
            float t = (logY - logMin) / (logMax - logMin);
            if (t <= 0.0f) t = 0.0f;
            else if (t >= 1.0f) t = 1.0f - 1e-6f;
            int bin = (int)(t * (float)(bins - 1));
            scratch[bin] += alpha;
            total += alpha;
        }
    }
    if (total <= 0.0f) return 0.0f;
    float half = total * 0.5f;
    float sum = 0.0f;
    for (int i = 0; i < bins; ++i) {
        sum += scratch[i];
        if (sum >= half) {
            float center = logMin + ((float)i + 0.5f) / (float)bins * (logMax - logMin);
            return center;
        }
    }
    return 0.0f;
}

static void hdr_stage_exposure(float *work, size_t width, size_t height, float stops) {
    if (fabsf(stops) < 1e-8f) return;
    float scale = powf(2.0f, stops);
    hdr_rows(height, ^(size_t y0, size_t y1) {
        for (size_t y = y0; y < y1; ++y) {
            float *row = work + y * width * 4;
            for (size_t x = 0; x < width; ++x) {
                float *p = row + x * 4;
                float alpha = p[3];
                if (!(alpha > 0.0f)) continue;
                float r, g, b;
                straight_rgb(p, alpha, &r, &g, &b);
                r *= scale;
                g *= scale;
                b *= scale;
                write_premul(p, r, g, b, alpha);
            }
        }
    });
}

static void hdr_stage_matrix(float *work, size_t width, size_t height, const float m[9]) {
    hdr_rows(height, ^(size_t y0, size_t y1) {
        for (size_t y = y0; y < y1; ++y) {
            float *row = work + y * width * 4;
            for (size_t x = 0; x < width; ++x) {
                float *p = row + x * 4;
                float alpha = p[3];
                if (!(alpha > 0.0f)) continue;
                float r, g, b;
                straight_rgb(p, alpha, &r, &g, &b);
                mat3_apply_straight(m, &r, &g, &b);
                write_premul(p, r, g, b, alpha);
            }
        }
    });
}

static void hdr_stage_contrast(float *work, size_t width, size_t height, float contrast, float *histScratch) {
    if (fabsf(contrast) < 1e-8f) return;
    float medianLog = weighted_median_log2(work, width, height, histScratch);
    float logPivot = medianLog;
    float slope = powf(2.0f, (contrast / 100.0f) * 0.5f);
    for (size_t i = 0; i < width * height; ++i) {
        float *p = work + i * 4;
        float alpha = p[3];
        if (!(alpha > 0.0f)) continue;
        float r, g, b;
        straight_rgb(p, alpha, &r, &g, &b);
        float y = rec709(r, g, b);
        if (y < kFloorY) continue;
        float logY = log2f(fmaxf(kFloorY, y));
        float newLog = logPivot + slope * (logY - logPivot);
        float newY = exp2f(newLog);
        float ratio = newY / y;
        r *= ratio;
        g *= ratio;
        b *= ratio;
        write_premul(p, r, g, b, alpha);
    }
}

static void hdr_stage_highlights(float *work, size_t width, size_t height, float highlights, float pivotLog) {
    if (fabsf(highlights) < 1e-8f) return;
    float amount = highlights / 100.0f;
    for (size_t i = 0; i < width * height; ++i) {
        float *p = work + i * 4;
        float alpha = p[3];
        if (!(alpha > 0.0f)) continue;
        float r, g, b;
        straight_rgb(p, alpha, &r, &g, &b);
        float y = rec709(r, g, b);
        if (y <= kFloorY) continue;
        float logY = log2f(fmaxf(kFloorY, y));
        if (logY <= pivotLog) continue;
        float t = logY - pivotLog;
        float newLog;
        if (amount < 0.0f) newLog = pivotLog + t / (1.0f - amount * t);
        else newLog = pivotLog + t * (1.0f + amount * t);
        float newY = exp2f(newLog);
        scale_luminance(&r, &g, &b, newY);
        write_premul(p, r, g, b, alpha);
    }
}

static void hdr_stage_whites(float *work, size_t width, size_t height, float whites) {
    if (fabsf(whites) < 1e-8f) return;
    float shift = (whites / 100.0f) * 0.35f;
    for (size_t i = 0; i < width * height; ++i) {
        float *p = work + i * 4;
        float alpha = p[3];
        if (!(alpha > 0.0f)) continue;
        float r, g, b;
        straight_rgb(p, alpha, &r, &g, &b);
        float y = rec709(r, g, b);
        if (y <= kFloorY) continue;
        float logY = log2f(fmaxf(kFloorY, y));
        float newY = exp2f(logY + shift);
        scale_luminance(&r, &g, &b, newY);
        write_premul(p, r, g, b, alpha);
    }
}

static void hdr_stage_blacks(float *work, size_t width, size_t height, float blacks) {
    if (fabsf(blacks) < 1e-8f) return;
    float lift = (blacks / 100.0f) * 0.08f;
    for (size_t i = 0; i < width * height; ++i) {
        float *p = work + i * 4;
        float alpha = p[3];
        if (!(alpha > 0.0f)) continue;
        float r, g, b;
        straight_rgb(p, alpha, &r, &g, &b);
        r += lift;
        g += lift;
        b += lift;
        write_premul(p, r, g, b, alpha);
    }
}

static void hdr_stage_shadows_global(float *work, size_t width, size_t height, float shadows) {
    if (fabsf(shadows) < 1e-8f) return;
    float lift = (shadows / 100.0f) * 0.4f;
    float gain = exp2f(lift);
    for (size_t i = 0; i < width * height; ++i) {
        float *p = work + i * 4;
        float alpha = p[3];
        if (!(alpha > 0.0f)) continue;
        float r, g, b;
        straight_rgb(p, alpha, &r, &g, &b);
        r *= gain;
        g *= gain;
        b *= gain;
        write_premul(p, r, g, b, alpha);
    }
}

static void hdr_stage_shadows_guided(float *work, size_t width, size_t height, const CameraRawHDRGradeParams *params) {
    int xCount = params->shadows_x_count;
    int kCount = params->shadows_k_count;
    const float *coefficients = params->shadows_coefficients;
    if (!coefficients || xCount < 2 || kCount < 1) {
        hdr_stage_shadows_global(work, width, height, params->shadows);
        return;
    }

    size_t bands = height < 64 ? 1 : 32;
    double *partTotal = (double *)calloc(bands, sizeof(double));
    double *partCount = (double *)calloc(bands, sizeof(double));
    double *partAll = (double *)calloc(bands, sizeof(double));
    double *partAllCount = (double *)calloc(bands, sizeof(double));
    if (!partTotal || !partCount || !partAll || !partAllCount) {
        free(partTotal);
        free(partCount);
        free(partAll);
        free(partAllCount);
        hdr_stage_shadows_global(work, width, height, params->shadows);
        return;
    }
    size_t bandSize = (height + bands - 1) / bands;
    dispatch_apply(bands, DISPATCH_APPLY_AUTO, ^(size_t band) {
        size_t y0 = band * bandSize, y1 = y0 + bandSize < height ? y0 + bandSize : height;
        double total = 0.0, count = 0.0, all = 0.0, allCount = 0.0;
        for (size_t y = y0; y < y1; ++y) {
            for (size_t x = 0; x < width; ++x) {
                const float *p = work + (y * width + x) * 4;
                float alpha = p[3];
                if (!(alpha > 0.0f)) continue;
                float r, g, b;
                straight_rgb(p, alpha, &r, &g, &b);
                float yLin = rec709(r, g, b);
                all += yLin;
                allCount += 1.0;
                const float *north = x > 0 ? work + (y * width + (x - 1)) * 4 : NULL;
                const float *south = x + 1 < width ? work + (y * width + (x + 1)) * 4 : NULL;
                const float *west = y > 0 ? work + ((y - 1) * width + x) * 4 : NULL;
                const float *east = y + 1 < height ? work + ((y + 1) * width + x) * 4 : NULL;
                int textured = 0;
                if (north && north[3] > 0.0f) {
                    float nr, ng, nb;
                    straight_rgb(north, north[3], &nr, &ng, &nb);
                    if (fabsf(ng - g) > 1e-6f) textured = 1;
                }
                if (!textured && south && south[3] > 0.0f) {
                    float sr, sg, sb;
                    straight_rgb(south, south[3], &sr, &sg, &sb);
                    if (fabsf(sg - g) > 1e-6f) textured = 1;
                }
                if (!textured && west && west[3] > 0.0f) {
                    float wr, wg, wb;
                    straight_rgb(west, west[3], &wr, &wg, &wb);
                    if (fabsf(wg - g) > 1e-6f) textured = 1;
                }
                if (!textured && east && east[3] > 0.0f) {
                    float er, eg, eb;
                    straight_rgb(east, east[3], &er, &eg, &eb);
                    if (fabsf(eg - g) > 1e-6f) textured = 1;
                }
                if (textured) {
                    total += yLin;
                    count += 1.0;
                }
            }
        }
        partTotal[band] = total;
        partCount[band] = count;
        partAll[band] = all;
        partAllCount[band] = allCount;
    });
    double total = 0.0, count = 0.0, all = 0.0, allCount = 0.0;
    for (size_t band = 0; band < bands; ++band) {
        total += partTotal[band];
        count += partCount[band];
        all += partAll[band];
        allCount += partAllCount[band];
    }
    free(partTotal);
    free(partCount);
    free(partAll);
    free(partAllCount);
    float key = log2f(fmaxf(kFloorY, count > 0.0 ? (float)(total / count) : allCount > 0.0 ? (float)(all / allCount) : 0.18f));

    size_t shortSide = width < height ? width : height;
    size_t scale = shortSide / 384;
    if (scale < 1) scale = 1;
    if (params->render_scale > 0.0f) {
        size_t rs = (size_t)lroundf(params->render_scale);
        if (rs > 0) scale = rs;
    }
    size_t lw = (width + scale - 1) / scale;
    size_t lh = (height + scale - 1) / scale;
    size_t cells = lw * lh;

    float *low = (float *)malloc(cells * 6 * sizeof(float));
    if (!low) return;
    float *weight = low + cells;
    float *mean = weight + cells;
    float *square = mean + cells;
    float *a = square + cells;
    float *b = a + cells;
    memset(low, 0, cells * 2 * sizeof(float));

    hdr_rows(lh, ^(size_t first, size_t last) {
        for (size_t ly = first; ly < last; ++ly) {
            size_t y0 = ly * scale;
            size_t y1 = y0 + scale < height ? y0 + scale : height;
            float *lowRow = low + ly * lw;
            float *weightRow = weight + ly * lw;
            for (size_t y = y0; y < y1; ++y) {
                for (size_t x = 0; x < width; ++x) {
                    const float *p = work + (y * width + x) * 4;
                    float alpha = p[3];
                    if (!(alpha > 0.0f)) continue;
                    float r, g, b;
                    straight_rgb(p, alpha, &r, &g, &b);
                    size_t lx = x / scale;
                    lowRow[lx] += log2f(fmaxf(kFloorY, rec709(r, g, b)));
                    weightRow[lx] += 1.0f;
                }
            }
            for (size_t x = 0; x < lw; ++x) lowRow[x] = weightRow[x] > 0.0f ? lowRow[x] / weightRow[x] : key;
        }
    });

    size_t lowShort = lw < lh ? lw : lh;
    int radius = (int)lroundf(0.25f * (float)lowShort);
    if (radius < 1) radius = 1;
    const float epsilon = 1.5f;
    int ok = box_mean_plane(low, mean, lw, lh, radius);
    if (ok) {
        hdr_bands(cells, ^(size_t first, size_t last) {
            for (size_t i = first; i < last; ++i) a[i] = low[i] * low[i];
        });
        ok = box_mean_plane(a, square, lw, lh, radius);
    }
    if (ok) {
        hdr_bands(cells, ^(size_t first, size_t last) {
            for (size_t i = first; i < last; ++i) {
                float variance = fmaxf(0.0f, square[i] - mean[i] * mean[i]);
                a[i] = variance / (variance + epsilon);
                b[i] = mean[i] - a[i] * mean[i];
            }
        });
        ok = box_mean_plane(a, mean, lw, lh, radius) && box_mean_plane(b, square, lw, lh, radius);
    }
    if (!ok) {
        free(low);
        return;
    }

    const float *ma = mean;
    const float *mb = square;
    size_t plane = (size_t)xCount * (size_t)kCount;
    float kp = fminf((float)(kCount - 1), fmaxf(0.0f, (key - params->shadows_k_low) / params->shadows_k_step));
    int k0 = (int)kp < kCount - 1 ? (int)kp : kCount - 1;
    int k1 = k0 + 1 < kCount ? k0 + 1 : k0;
    float kt = kp - (float)k0;

    hdr_rows(height, ^(size_t yFirst, size_t yLast) {
        for (size_t y = yFirst; y < yLast; ++y) {
            float fy = fminf((float)(lh - 1), fmaxf(0.0f, (y + 0.5f) / (float)scale - 0.5f));
            size_t y0 = (size_t)fy;
            size_t y1 = y0 + 1 < lh ? y0 + 1 : y0;
            float ty = fy - (float)y0;
            for (size_t x = 0; x < width; ++x) {
                float *p = work + (y * width + x) * 4;
                float alpha = p[3];
                if (!(alpha > 0.0f)) continue;
                float r, g, b;
                straight_rgb(p, alpha, &r, &g, &b);
                float yLin = rec709(r, g, b);
                if (yLin <= kFloorY) continue;
                float fx = fminf((float)(lw - 1), fmaxf(0.0f, (x + 0.5f) / (float)scale - 0.5f));
                size_t x0 = (size_t)fx;
                size_t x1 = x0 + 1 < lw ? x0 + 1 : x0;
                float tx = fx - (float)x0;
                float sa = (ma[y0 * lw + x0] * (1.0f - tx) + ma[y0 * lw + x1] * tx) * (1.0f - ty) +
                           (ma[y1 * lw + x0] * (1.0f - tx) + ma[y1 * lw + x1] * tx) * ty;
                float sb = (mb[y0 * lw + x0] * (1.0f - tx) + mb[y1 * lw + x1] * tx) * (1.0f - ty) +
                           (mb[y1 * lw + x0] * (1.0f - tx) + mb[y1 * lw + x1] * tx) * ty;
                float level = log2f(yLin);
                float region = sa * level + sb;
                float detail = level - region;
                float xp = fminf((float)(xCount - 1), fmaxf(0.0f, (region - key - params->shadows_x_low) / params->shadows_x_step));
                int x0c = (int)xp < xCount - 1 ? (int)xp : xCount - 2;
                float xt = xp - (float)x0c;
                float term[3] = {0, 0, 0};
                int terms = params->shadows_coeff_terms > 0 ? params->shadows_coeff_terms : 3;
                if (terms > 3) terms = 3;
                for (int t = 0; t < terms; ++t) {
                    const float *c = coefficients + (size_t)t * plane;
                    float row0 = c[k0 * xCount + x0c] * (1.0f - xt) + c[k0 * xCount + x0c + 1] * xt;
                    float row1 = c[k1 * xCount + x0c] * (1.0f - xt) + c[k1 * xCount + x0c + 1] * xt;
                    term[t] = row0 * (1.0f - kt) + row1 * kt;
                }
                float lift = term[0] + term[1] * fmaxf(detail, 0.0f) + term[2] * fminf(detail, 0.0f);
                float gain = exp2f(lift);
                r *= gain;
                g *= gain;
                b *= gain;
                write_premul(p, r, g, b, alpha);
            }
        }
    });
    free(low);
}

static float hdr_curve_apply(const float *lut, float linear) {
    float enc = deep_extended_encoded(linear);
    if (enc >= 0.0f && enc <= 1.0f) return deep_extended_linear(lut_lerp(lut, enc));
    float at1 = deep_extended_linear(lut_lerp(lut, 1.0f));
    float near1 = deep_extended_linear(lut_lerp(lut, 0.99f));
    float slopeHigh = (at1 - near1) * 100.0f;
    if (enc > 1.0f) return at1 + slopeHigh * (enc - 1.0f);
    float at0 = deep_extended_linear(lut_lerp(lut, 0.0f));
    float near0 = deep_extended_linear(lut_lerp(lut, 0.01f));
    float slopeLow = (at0 - near0) * 100.0f;
    return at0 + slopeLow * enc;
}

static void hdr_stage_curves(float *work, size_t width, size_t height, const CameraRawHDRGradeParams *params) {
    for (size_t i = 0; i < width * height; ++i) {
        float *p = work + i * 4;
        float alpha = p[3];
        if (!(alpha > 0.0f)) continue;
        float r, g, b;
        straight_rgb(p, alpha, &r, &g, &b);
        r = hdr_curve_apply(params->curve_tone, r);
        g = hdr_curve_apply(params->curve_tone, g);
        b = hdr_curve_apply(params->curve_tone, b);
        r = hdr_curve_apply(params->curve_red, r);
        g = hdr_curve_apply(params->curve_green, g);
        b = hdr_curve_apply(params->curve_blue, b);
        write_premul(p, r, g, b, alpha);
    }
}

static void hdr_stage_mixer(float *work, size_t width, size_t height, const CameraRawHDRGradeParams *params) {
    for (size_t i = 0; i < width * height; ++i) {
        float *p = work + i * 4;
        float alpha = p[3];
        if (!(alpha > 0.0f)) continue;
        float r, g, b;
        straight_rgb(p, alpha, &r, &g, &b);
        float h, s, l;
        rgb_to_hsl(r, g, b, &h, &s, &l);
        float hueDelta = 0.0f, satDelta = 0.0f, lumDelta = 0.0f, weightSum = 0.0f;
        for (int j = 0; j < CAMERA_RAW_HDR_MIXER_FAMILIES; ++j) {
            float dist = circular_distance(h, kMixerCenters[j]);
            float w = 1.0f - dist / (40.0f / 360.0f);
            if (w <= 0.0f) continue;
            hueDelta += params->mixer_hue[j] * w * (30.0f / 360.0f);
            satDelta += params->mixer_sat[j] * w;
            lumDelta += params->mixer_lum[j] * w * 0.25f;
            weightSum += w;
        }
        if (weightSum > 1.0f) {
            hueDelta /= weightSum;
            satDelta /= weightSum;
            lumDelta /= weightSum;
        }
        h += hueDelta;
        if (h < 0.0f) h += 1.0f;
        if (h >= 1.0f) h -= 1.0f;
        s *= 1.0f + satDelta;
        l += lumDelta;
        hsl_to_rgb(h, s, l, &r, &g, &b);
        write_premul(p, r, g, b, alpha);
    }
}

static void hdr_stage_point_colors(float *work, size_t width, size_t height, const CameraRawHDRGradeParams *params) {
    int pointCount = params->point_color_count;
    if (pointCount <= 0) return;
    if (pointCount > CAMERA_RAW_HDR_POINT_COLORS) pointCount = CAMERA_RAW_HDR_POINT_COLORS;
    for (size_t i = 0; i < width * height; ++i) {
        float *p = work + i * 4;
        float alpha = p[3];
        if (!(alpha > 0.0f)) continue;
        float r, g, b;
        straight_rgb(p, alpha, &r, &g, &b);
        float h, s, l;
        rgb_to_hsl(r, g, b, &h, &s, &l);
        for (int j = 0; j < pointCount; ++j) {
            const float *point = params->point_color + j * 9;
            float w = point_weight(h, s, l, point);
            if (w <= 0.0f) continue;
            h += point[3] * w * (30.0f / 360.0f);
            s *= 1.0f + point[4] * w;
            l += point[5] * w * 0.25f;
        }
        if (h < 0.0f) h += 1.0f;
        if (h >= 1.0f) h -= 1.0f;
        hsl_to_rgb(h, s, l, &r, &g, &b);
        write_premul(p, r, g, b, alpha);
    }
}

static void hdr_stage_color_grading(float *work, size_t width, size_t height, const CameraRawHDRGradeParams *params) {
    float balance = params->grade_balance;
    float blending = params->grade_blending;
    float wheels[4][3] = {
        {params->grade_shadow_hue, params->grade_shadow_sat, params->grade_shadow_lum},
        {params->grade_mid_hue, params->grade_mid_sat, params->grade_mid_lum},
        {params->grade_high_hue, params->grade_high_sat, params->grade_high_lum},
        {params->grade_global_hue, params->grade_global_sat, params->grade_global_lum},
    };
    for (size_t i = 0; i < width * height; ++i) {
        float *p = work + i * 4;
        float alpha = p[3];
        if (!(alpha > 0.0f)) continue;
        float r, g, b;
        straight_rgb(p, alpha, &r, &g, &b);
        float y = rec709(r, g, b);
        float logY = log2f(fmaxf(kFloorY, y));
        float split = 0.5f - balance * 0.2f;
        float reach = 0.12f + blending * 0.38f;
        float shadowW = fmaxf(0.0f, fminf(1.0f, (split + reach - logY) / fmaxf(0.05f, reach * 2.0f)));
        float highlightW = fmaxf(0.0f, fminf(1.0f, (logY - (split - reach)) / fmaxf(0.05f, reach * 2.0f)));
        float midW = fmaxf(0.0f, fminf(1.0f, 1.0f - fabsf(logY - split) / (0.35f + reach)));
        float sum = shadowW + midW + highlightW;
        if (sum > 1e-4f) {
            shadowW /= sum;
            midW /= sum;
            highlightW /= sum;
        }
        float weights[4] = {shadowW, midW, highlightW, 1.0f};
        for (int wheel = 0; wheel < 4; ++wheel) {
            float wh = wheels[wheel][0], ws = wheels[wheel][1], wl = wheels[wheel][2];
            float w = weights[wheel];
            if (w <= 0.0f || (fabsf(ws) < 1e-8f && fabsf(wl) < 1e-8f)) continue;
            float cr, cg, cb;
            hsl_to_rgb(wh, 1.0f, 0.5f, &cr, &cg, &cb);
            r += (cr - 0.5f) * ws * w * 0.85f;
            g += (cg - 0.5f) * ws * w * 0.85f;
            b += (cb - 0.5f) * ws * w * 0.85f;
            if (fabsf(wl) > 1e-8f) scale_luminance(&r, &g, &b, y + wl * 0.25f * w);
        }
        write_premul(p, r, g, b, alpha);
    }
}

static void hdr_stage_shadow_tint(float *work, size_t width, size_t height, float shadowTint) {
    if (fabsf(shadowTint) < 1e-8f) return;
    float tint = shadowTint / 100.0f;
    for (size_t i = 0; i < width * height; ++i) {
        float *p = work + i * 4;
        float alpha = p[3];
        if (!(alpha > 0.0f)) continue;
        float r, g, b;
        straight_rgb(p, alpha, &r, &g, &b);
        float y = rec709(r, g, b);
        if (y >= 0.35f) continue;
        float h, s, l;
        rgb_to_hsl(r, g, b, &h, &s, &l);
        h += tint * 0.06f;
        if (h < 0.0f) h += 1.0f;
        if (h >= 1.0f) h -= 1.0f;
        hsl_to_rgb(h, s, l, &r, &g, &b);
        write_premul(p, r, g, b, alpha);
    }
}

static size_t hdr_clamped_index(int index, size_t limit) {
    if (index < 0) return 0;
    if ((size_t)index >= limit) return limit - 1;
    return (size_t)index;
}

static int hdr_box_blur_plane_temp(const float *src, float *dst, size_t planeW, size_t planeH, int radius,
                                   float *temp) {
    if (radius < 1) {
        memcpy(dst, src, planeW * planeH * sizeof(float));
        return 1;
    }
    if (!temp) return 0;
    int window = radius * 2 + 1;
    hdr_rows(planeH, ^(size_t first, size_t last) {
        for (size_t y = first; y < last; ++y) {
            double sum = 0.0;
            for (int k = -radius; k <= radius; ++k) sum += src[y * planeW + hdr_clamped_index(k, planeW)];
            for (size_t x = 0; x < planeW; ++x) {
                temp[y * planeW + x] = (float)(sum / (double)window);
                sum += src[y * planeW + hdr_clamped_index((int)x + radius + 1, planeW)];
                sum -= src[y * planeW + hdr_clamped_index((int)x - radius, planeW)];
            }
        }
    });
    // Column-major vertical blur; row banding here regresses large HDR frames.
    for (size_t x = 0; x < planeW; ++x) {
        double sum = 0.0;
        for (int k = -radius; k <= radius; ++k) sum += temp[hdr_clamped_index(k, planeH) * planeW + x];
        for (size_t y = 0; y < planeH; ++y) {
            dst[y * planeW + x] = (float)(sum / (double)window);
            sum += temp[hdr_clamped_index((int)y + radius + 1, planeH) * planeW + x];
            sum -= temp[hdr_clamped_index((int)y - radius, planeH) * planeW + x];
        }
    }
    return 1;
}

static int hdr_box_blur_plane(const float *src, float *dst, size_t planeW, size_t planeH, int radius) {
    float *temp = (float *)malloc(planeW * planeH * sizeof(float));
    if (!temp) return 0;
    int ok = hdr_box_blur_plane_temp(src, dst, planeW, planeH, radius, temp);
    free(temp);
    return ok;
}

typedef struct {
    float *mean;
    float *square;
    float *a;
    float *b;
    float *blurTemp;
    size_t capacity;
} HDRGuidedScratch;

static int hdr_guided_filter_plane_scratch(const float *src, float *dst, size_t planeW, size_t planeH, int radius,
                                           float epsilon, HDRGuidedScratch *scratch) {
    size_t count = planeW * planeH;
    if (!scratch || scratch->capacity < count) return 0;
    float *mean = scratch->mean, *square = scratch->square, *a = scratch->a, *b = scratch->b,
          *blurTemp = scratch->blurTemp;
    int ok = hdr_box_blur_plane_temp(src, mean, planeW, planeH, radius, blurTemp);
    if (ok) {
        hdr_bands(count, ^(size_t first, size_t last) {
            for (size_t i = first; i < last; ++i) a[i] = src[i] * src[i];
        });
        ok = hdr_box_blur_plane_temp(a, square, planeW, planeH, radius, blurTemp);
    }
    if (ok) {
        hdr_bands(count, ^(size_t first, size_t last) {
            for (size_t i = first; i < last; ++i) {
                float variance = square[i] - mean[i] * mean[i];
                a[i] = variance / (variance + epsilon);
                b[i] = mean[i] - a[i] * mean[i];
            }
        });
        ok = hdr_box_blur_plane_temp(a, mean, planeW, planeH, radius, blurTemp)
            && hdr_box_blur_plane_temp(b, square, planeW, planeH, radius, blurTemp);
    }
    if (ok) {
        hdr_bands(count, ^(size_t first, size_t last) {
            for (size_t i = first; i < last; ++i) dst[i] = mean[i] * src[i] + square[i];
        });
    }
    return ok;
}

static int hdr_guided_filter_plane(const float *src, float *dst, size_t planeW, size_t planeH, int radius,
                                   float epsilon) {
    size_t count = planeW * planeH;
    float *mean = (float *)malloc(count * sizeof(float));
    float *square = (float *)malloc(count * sizeof(float));
    float *a = (float *)malloc(count * sizeof(float));
    float *b = (float *)malloc(count * sizeof(float));
    float *blurTemp = (float *)malloc(count * sizeof(float));
    HDRGuidedScratch scratch = { mean, square, a, b, blurTemp, count };
    int ok = mean && square && a && b && blurTemp && hdr_guided_filter_plane_scratch(src, dst, planeW, planeH, radius,
                                                                                     epsilon, &scratch);
    free(mean);
    free(square);
    free(a);
    free(b);
    free(blurTemp);
    return ok;
}

static int hdr_effects_radius(double base, double scale) {
    double radius = base * (scale > 0.0 ? scale : 1.0);
    if (radius < 1.0) radius = 1.0;
    if (radius > 64.0) radius = 64.0;
    return (int)lround(radius);
}

static float hdr_sample_plane(const float *plane, size_t planeW, size_t planeH, double x, double y) {
    if (x < 0.0) x = 0.0;
    if (y < 0.0) y = 0.0;
    if (x > (double)(planeW - 1)) x = (double)(planeW - 1);
    if (y > (double)(planeH - 1)) y = (double)(planeH - 1);
    size_t x0 = (size_t)x, y0 = (size_t)y;
    size_t x1 = x0 + 1 < planeW ? x0 + 1 : x0;
    size_t y1 = y0 + 1 < planeH ? y0 + 1 : y0;
    double fx = x - (double)x0, fy = y - (double)y0;
    double top = plane[y0 * planeW + x0] * (1.0 - fx) + plane[y0 * planeW + x1] * fx;
    double bottom = plane[y1 * planeW + x0] * (1.0 - fx) + plane[y1 * planeW + x1] * fx;
    return (float)(top * (1.0 - fy) + bottom * fy);
}

static int hdr_directional_glow_plane(const float *src, float *dst, size_t planeW, size_t planeH, int reach,
                                      double directionDegrees, double softness, int bidirectional) {
    if (reach < 1) {
        memcpy(dst, src, planeW * planeH * sizeof(float));
        return 1;
    }
    double radians = directionDegrees * (double)M_PI / 180.0;
    double ux = cos(radians), uy = -sin(radians);
    double taper = fmin(1.0, fmax(0.0, softness / 100.0));
    int taps = bidirectional ? 2 * reach + 1 : reach + 1;
    if (taps > 33) taps = 33;
    if (taps < 2) taps = 2;
    double first = bidirectional ? -(double)reach : 0.0;
    double last = (double)reach;
    double step = (last - first) / (double)(taps - 1);
    if (step <= 0.0) step = 1.0;
    double *weights = (double *)malloc((size_t)taps * sizeof(double));
    if (!weights) return 0;
    double total = 0.0;
    for (int i = 0; i < taps; ++i) {
        double distance = fabs(first + step * (double)i) / (double)(reach > 0 ? reach : 1);
        double weight = 1.0 - taper * fmin(1.0, distance);
        weights[i] = weight > 0.0 ? weight : 0.0;
        total += weights[i];
    }
    if (total <= 0.0) total = 1.0;
    for (size_t y = 0; y < planeH; ++y) {
        for (size_t x = 0; x < planeW; ++x) {
            double sum = 0.0;
            for (int i = 0; i < taps; ++i) {
                double offset = first + step * (double)i;
                sum += weights[i] * hdr_sample_plane(src, planeW, planeH, (double)x - ux * offset, (double)y - uy * offset);
            }
            dst[y * planeW + x] = (float)(sum / total);
        }
    }
    free(weights);
    return 1;
}

static inline uint32_t hdr_mix32(uint32_t x) {
    x ^= x >> 16;
    x *= 0x7feb352dU;
    x ^= x >> 15;
    x *= 0x846ca68bU;
    x ^= x >> 16;
    return x;
}

static inline float hdr_lattice(int64_t ix, int64_t iy, uint32_t seed) {
    uint32_t h = hdr_mix32((uint32_t)ix * 0x9E3779B1U ^ hdr_mix32((uint32_t)iy * 0x85EBCA77U ^ seed));
    return (float)(h & 0xFFFFU) / 65535.0f + (float)(h >> 16) / 65535.0f - 1.0f;
}

static inline float hdr_grain_field(double u, double v, double scale, uint32_t seed) {
    double cellX = floor(u / scale), cellY = floor(v / scale);
    float tx = (float)(u / scale - cellX), ty = (float)(v / scale - cellY);
    tx = tx * tx * (3.0f - 2.0f * tx);
    ty = ty * ty * (3.0f - 2.0f * ty);
    int64_t ix = (int64_t)cellX, iy = (int64_t)cellY;
    float n00 = hdr_lattice(ix, iy, seed), n10 = hdr_lattice(ix + 1, iy, seed);
    float n01 = hdr_lattice(ix, iy + 1, seed), n11 = hdr_lattice(ix + 1, iy + 1, seed);
    float top = n00 + (n10 - n00) * tx, bottom = n01 + (n11 - n01) * tx;
    return (top + (bottom - top) * ty) * 1.6f;
}

static void hdr_fill_log_luma(const float *work, float *logLuma, size_t width, size_t height) {
    hdr_rows(height, ^(size_t first, size_t last) {
        for (size_t y = first; y < last; ++y) {
            for (size_t x = 0; x < width; ++x) {
                size_t i = y * width + x;
                const float *p = work + i * 4;
                float alpha = p[3];
                if (!(alpha > 0.0f)) {
                    logLuma[i] = log2f(kFloorY);
                    continue;
                }
                float r, g, b;
                straight_rgb(p, alpha, &r, &g, &b);
                logLuma[i] = log2f(fmaxf(kFloorY, rec709(r, g, b)));
            }
        }
    });
}

static void hdr_fill_luma(const float *work, float *luma, size_t width, size_t height) {
    for (size_t i = 0; i < width * height; ++i) {
        const float *p = work + i * 4;
        float alpha = p[3];
        if (!(alpha > 0.0f)) {
            luma[i] = 0.0f;
            continue;
        }
        float r, g, b;
        straight_rgb(p, alpha, &r, &g, &b);
        luma[i] = rec709(r, g, b);
    }
}

static void hdr_stage_texture_clarity(float *work, size_t width, size_t height, const CameraRawHDRGradeParams *params) {
    float texture = params->texture, clarity = params->clarity;
    if (fabsf(texture) < 1e-8f && fabsf(clarity) < 1e-8f) return;
    size_t count = width * height;
    float *planes = (float *)malloc(count * 8 * sizeof(float));
    if (!planes) return;
    float *logLuma = planes;
    float *fine = planes + count;
    float *coarse = planes + 2 * count;
    float *mean = planes + 3 * count;
    float *square = planes + 4 * count;
    float *a = planes + 5 * count;
    float *b = planes + 6 * count;
    float *blurTemp = planes + 7 * count;
    HDRGuidedScratch scratch = { mean, square, a, b, blurTemp, count };
    hdr_fill_log_luma(work, logLuma, width, height);
    double side = (double)(width > height ? width : height);
    int failed = 0;
    if (fabsf(texture) > 1e-8f) {
        int radius = (int)fmax(1.0, lround(side * 8.0 / 1456.0));
        if (!hdr_guided_filter_plane_scratch(logLuma, fine, width, height, radius, 0.01f, &scratch)) failed = 1;
    }
    if (!failed && fabsf(clarity) > 1e-8f) {
        int radius = (int)fmax(2.0, lround(side * 32.0 / 1456.0));
        if (!hdr_guided_filter_plane_scratch(logLuma, coarse, width, height, radius, 0.01f, &scratch)) failed = 1;
    }
    if (!failed) {
        hdr_rows(height, ^(size_t first, size_t last) {
            for (size_t y = first; y < last; ++y) {
                for (size_t x = 0; x < width; ++x) {
                    size_t i = y * width + x;
                    float *p = work + i * 4;
                    float alpha = p[3];
                    if (!(alpha > 0.0f)) continue;
                    float r, g, b;
                    straight_rgb(p, alpha, &r, &g, &b);
                    float logY = logLuma[i];
                    float detail = 0.0f;
                    if (fabsf(texture) > 1e-8f)
                        detail += (texture / 100.0f) * (texture > 0.0f ? 0.6f : 0.5f) * (logY - fine[i]);
                    if (fabsf(clarity) > 1e-8f)
                        detail += (clarity / 100.0f) * (clarity > 0.0f ? 0.85f : 0.5f) * (logY - coarse[i]);
                    if (fabsf(detail) > 1e-8f) {
                        float newY = exp2f(logY + detail);
                        scale_luminance(&r, &g, &b, newY);
                        write_premul(p, r, g, b, alpha);
                    }
                }
            }
        });
    }
    free(planes);
}

static void hdr_dehaze_airlight(const float *work, size_t width, size_t height, float *haze, float *scratch) {
    enum { bins = 4096 };
    const float logMin = -16.0f, logMax = 16.0f;
    memset(scratch, 0, bins * sizeof(float));
    double sum[3] = {0.0, 0.0, 0.0}, weight = 0.0, total = 0.0;
    for (size_t i = 0; i < width * height; ++i) {
        const float *p = work + i * 4;
        float alpha = p[3];
        if (!(alpha > 0.0f)) continue;
        float r, g, b;
        straight_rgb(p, alpha, &r, &g, &b);
        float logY = log2f(fmaxf(kFloorY, rec709(r, g, b)));
        float t = (logY - logMin) / (logMax - logMin);
        if (t <= 0.0f) t = 0.0f;
        else if (t >= 1.0f) t = 1.0f - 1e-6f;
        int bin = (int)(t * (float)(bins - 1));
        scratch[bin] += alpha;
        total += alpha;
    }
    if (total <= 0.0f) {
        haze[0] = haze[1] = haze[2] = 1.0f;
        return;
    }
    float target = (float)(total * 0.01);
    float above = 0.0f;
    int threshold = bins - 1;
    for (; threshold > 0 && above + scratch[threshold] < target; --threshold) above += scratch[threshold];
    float edge = logMin + ((float)threshold + 0.5f) / (float)bins * (logMax - logMin);
    for (size_t i = 0; i < width * height; ++i) {
        const float *p = work + i * 4;
        float alpha = p[3];
        if (!(alpha > 0.0f)) continue;
        float r, g, b;
        straight_rgb(p, alpha, &r, &g, &b);
        if (log2f(fmaxf(kFloorY, rec709(r, g, b))) < edge) continue;
        sum[0] += (double)r * alpha;
        sum[1] += (double)g * alpha;
        sum[2] += (double)b * alpha;
        weight += alpha;
    }
    haze[0] = weight > 0.0f ? (float)(sum[0] / weight) : 1.0f;
    haze[1] = weight > 0.0f ? (float)(sum[1] / weight) : 1.0f;
    haze[2] = weight > 0.0f ? (float)(sum[2] / weight) : 1.0f;
}

static void hdr_apply_dehaze(float *r, float *g, float *b, float amount, const float haze[3]) {
    float d = amount / 100.0f;
    float c[3] = {*r, *g, *b};
    if (d < 0.0f) {
        float veil = 0.3f * powf(-d, 1.3f);
        for (int k = 0; k < 3; ++k) c[k] = c[k] * (1.0f - veil) + haze[k] * veil;
    } else {
        float dark = 1.0f;
        for (int k = 0; k < 3; ++k) dark = fminf(dark, c[k] / fmaxf(haze[k], 1e-3f));
        float transmission = fmaxf(0.5f, 1.0f - 0.7f * d * dark);
        for (int k = 0; k < 3; ++k) c[k] = (c[k] - haze[k]) / transmission + haze[k];
    }
    *r = c[0];
    *g = c[1];
    *b = c[2];
}

static void hdr_stage_dehaze(float *work, size_t width, size_t height, float amount, float *histScratch) {
    if (fabsf(amount) < 1e-8f) return;
    float haze[3];
    hdr_dehaze_airlight(work, width, height, haze, histScratch);
    for (size_t i = 0; i < width * height; ++i) {
        float *p = work + i * 4;
        float alpha = p[3];
        if (!(alpha > 0.0f)) continue;
        float r, g, b;
        straight_rgb(p, alpha, &r, &g, &b);
        hdr_apply_dehaze(&r, &g, &b, amount, haze);
        write_premul(p, r, g, b, alpha);
    }
}

static double hdr_vignette_mask(size_t x, size_t y, size_t width, size_t height, double midpoint, double roundness,
                                double feather) {
    double nx = ((double)x + 0.5) / (double)width * 2.0 - 1.0;
    double ny = ((double)y + 0.5) / (double)height * 2.0 - 1.0;
    double square = fmax(fabs(nx), fabs(ny));
    double circle = hypot(nx, ny) / sqrt(2.0);
    double shape = (1.0 - roundness / 100.0) * 0.5;
    double dist = circle + (square - circle) * shape;
    double start = (midpoint / 100.0) * 0.85;
    double soft = feather / 100.0;
    if (soft < 0.05) soft = 0.05;
    double t = (dist - start) / soft;
    if (t < 0.0) t = 0.0;
    if (t > 1.0) t = 1.0;
    return t * t * (3.0 - 2.0 * t);
}

static void hdr_apply_vignette(float *r, float *g, float *b, size_t x, size_t y, size_t width, size_t height,
                               const CameraRawHDRGradeParams *params) {
    if (fabsf(params->vignette_amount) < 1e-8f) return;
    double mask = hdr_vignette_mask(x, y, width, height, (double)params->vignette_midpoint + 5.9,
                                    fmin(100.0, 100.0 + (double)params->vignette_roundness),
                                    (double)params->vignette_feather);
    double effect = ((double)params->vignette_amount / 100.0) * mask;
    int style = params->vignette_style;
    if (style == 0 && mask > 0.0) {
        double bright = (*r * 0.2126 + *g * 0.7152 + *b * 0.0722 - 0.45) / 0.55;
        if (bright < 0.0) bright = 0.0;
        if (bright > 1.0) bright = 1.0;
        if (params->vignette_amount < 0.0f) {
            double ease = (1.0 - 0.3 * bright) * (1.0 - ((double)params->vignette_highlights / 100.0) * bright);
            double gain = exp(-5.8 * pow(-(double)params->vignette_amount / 100.0, 1.43) * mask * ease);
            *r *= (float)gain;
            *g *= (float)gain;
            *b *= (float)gain;
        } else {
            double a = (double)params->vignette_amount / 100.0;
            double toward = pow(a, 0.85) * pow(mask, 1.0 + 1.5 * (1.0 - a));
            *r += (float)((1.0 - (double)*r) * toward);
            *g += (float)((1.0 - (double)*g) * toward);
            *b += (float)((1.0 - (double)*b) * toward);
        }
        return;
    }
    if (effect < 0.0) {
        float factor = (float)(1.0 + effect);
        *r *= factor;
        *g *= factor;
        *b *= factor;
    } else if (effect > 0.0) {
        *r += (float)((1.0 - (double)*r) * effect);
        *g += (float)((1.0 - (double)*g) * effect);
        *b += (float)((1.0 - (double)*b) * effect);
    }
    if (style == 1 && mask > 0.0) {
        float lum = rec709(*r, *g, *b);
        float sat = (float)(1.0 - 0.75 * mask * fabs((double)params->vignette_amount / 100.0));
        *r = lum + (*r - lum) * sat;
        *g = lum + (*g - lum) * sat;
        *b = lum + (*b - lum) * sat;
    }
}

static void hdr_stage_vignette(float *work, size_t width, size_t height, const CameraRawHDRGradeParams *params) {
    if (fabsf(params->vignette_amount) < 1e-8f) return;
    for (size_t y = 0; y < height; ++y) {
        for (size_t x = 0; x < width; ++x) {
            float *p = work + (y * width + x) * 4;
            float alpha = p[3];
            if (!(alpha > 0.0f)) continue;
            float r, g, b;
            straight_rgb(p, alpha, &r, &g, &b);
            hdr_apply_vignette(&r, &g, &b, x, y, width, height, params);
            write_premul(p, r, g, b, alpha);
        }
    }
}

static void hdr_stage_glow(float *work, size_t width, size_t height, const CameraRawHDRGradeParams *params) {
    if (!(params->glow > 0.0f)) return;
    size_t count = width * height;
    float *luma = (float *)malloc(count * 2 * sizeof(float));
    if (!luma) return;
    float *glowPlane = luma + count;
    hdr_fill_luma(work, luma, width, height);
    double spread = (double)params->glow_spread / 100.0;
    double base = params->glow_style == 1 ? 2.0 : 5.0;
    double widened = base * (1.0 + spread);
    if (widened < 1.0) widened = 1.0;
    int glowRadius = hdr_effects_radius(widened, params->render_scale);
    float threshold = 0.55f + 0.4f * (params->glow_range / 100.0f);
    float denom = 1.0f - threshold;
    if (denom < 0.05f) denom = 0.05f;
    float *source = (float *)malloc(count * sizeof(float));
    int failed = !source;
    if (!failed) {
        for (size_t i = 0; i < count; ++i) {
            float t = (luma[i] - threshold) / denom;
            if (t < 0.0f) t = 0.0f;
            if (t > 1.0f) t = 1.0f;
            source[i] = t;
        }
        if (params->glow_style == 3 || params->glow_style == 4) {
            failed = !hdr_directional_glow_plane(source, glowPlane, width, height, glowRadius, params->glow_direction,
                                                 params->glow_softness, params->glow_style == 4);
        } else {
            failed = !hdr_box_blur_plane(source, glowPlane, width, height, glowRadius);
        }
    }
    free(source);
    if (!failed) {
        double warmth = (double)params->glow_warmth / 100.0;
        float glowRed, glowGreen, glowBlue, glowGain;
        if (params->glow_style == 2) {
            glowRed = 1.0f;
            glowGreen = (float)(0.35 - 0.3 * warmth);
            glowBlue = (float)(0.2 - 0.2 * warmth);
            glowGain = 1.0f;
        } else {
            glowRed = (float)(0.75 + 0.25 * warmth);
            glowGreen = (float)(0.6 + 0.2 * warmth);
            glowBlue = (float)(0.75 - 0.6 * warmth);
            glowGain = params->glow_style == 1 ? 1.4f : 1.0f;
        }
        for (size_t i = 0; i < count; ++i) {
            float *p = work + i * 4;
            float alpha = p[3];
            if (!(alpha > 0.0f)) continue;
            float r, g, b;
            straight_rgb(p, alpha, &r, &g, &b);
            float add = glowPlane[i] * (params->glow / 100.0f) * glowGain;
            r += add * glowRed;
            g += add * glowGreen;
            b += add * glowBlue;
            write_premul(p, r, g, b, alpha);
        }
    }
    free(luma);
}

static void hdr_stage_grain(float *work, size_t width, size_t height, const CameraRawHDRGradeParams *params) {
    if (!(params->grain_amount > 0.0f) || !(params->grain_units_per_pixel > 0.0f)) return;
    double size = params->grain_size > 0.0f ? (double)params->grain_size : 1.0;
    float strength = (params->grain_amount > 100.0f ? 1.0f : params->grain_amount / 100.0f) * 0.35f;
    float rough = params->grain_roughness < 0.0f ? 0.0f
        : params->grain_roughness > 100.0f ? 1.0f : params->grain_roughness / 100.0f;
    uint32_t fineSeed = hdr_mix32(params->grain_seed ^ 0xA511E9B3U);
    double detailSize = fmax(0.5, size * 0.35);
    for (size_t y = 0; y < height; ++y) {
        double v = (double)params->grain_origin_y + ((double)y + 0.5) * (double)params->grain_units_per_pixel;
        for (size_t x = 0; x < width; ++x) {
            float *p = work + (y * width + x) * 4;
            float alpha = p[3];
            if (!(alpha > 0.0f)) continue;
            double u = (double)params->grain_origin_x + ((double)x + 0.5) * (double)params->grain_units_per_pixel;
            float smooth = hdr_grain_field(u, v, size, params->grain_seed);
            float fine = hdr_grain_field(u, v, detailSize, fineSeed);
            float noise = smooth + (fine - smooth) * rough;
            float r, g, b;
            straight_rgb(p, alpha, &r, &g, &b);
            float level = rec709(r, g, b);
            float mid = level > 1.0f ? 1.0f : level;
            float delta = noise * strength * (0.4f + 2.4f * mid * (1.0f - mid));
            r += delta;
            g += delta;
            b += delta;
            write_premul(p, r, g, b, alpha);
        }
    }
}

static float hdr_sharpen_edge_at(const float *luma, size_t width, size_t height, size_t x, size_t y, int radius) {
    if (radius < 1) radius = 1;
    float center = luma[y * width + x];
    float sum = 0.0f;
    int count = 0;
    for (int dy = -radius; dy <= radius; dy += radius) {
        for (int dx = -radius; dx <= radius; dx += radius) {
            if (dx == 0 && dy == 0) continue;
            long sx = (long)x + dx, sy = (long)y + dy;
            if (sx < 0 || sy < 0 || (size_t)sx >= width || (size_t)sy >= height) continue;
            sum += fabsf(luma[(size_t)sy * width + (size_t)sx] - center);
            count++;
        }
    }
    return count ? sum / (float)count : 0.0f;
}

static double hdr_noise_sigma(const float *luma, const float *coverage, size_t width, size_t height) {
    if (width < 3 || height < 3) return 0.0;
    double sum = 0.0;
    size_t count = 0;
    for (size_t y = 1; y + 1 < height; ++y) {
        const float *up = luma + (y - 1) * width, *row = luma + y * width, *down = luma + (y + 1) * width;
        for (size_t x = 1; x + 1 < width; ++x) {
            if (coverage[y * width + x] < 0.5f) continue;
            double lap = (double)up[x - 1] - 2.0 * (double)up[x] + (double)up[x + 1] - 2.0 * (double)row[x - 1]
                + 4.0 * (double)row[x] - 2.0 * (double)row[x + 1] + (double)down[x - 1] - 2.0 * (double)down[x]
                + (double)down[x + 1];
            sum += fabs(lap);
            count++;
        }
    }
    return count ? sqrt(M_PI / 2.0) * sum / (6.0 * (double)count) : 0.0;
}

static void hdr_stage_detail(float *work, size_t width, size_t height, const CameraRawHDRGradeParams *params) {
    if (params->sharpen_amount <= 0.0f && params->noise_luminance <= 0.0f && params->noise_color <= 0.0f) return;
    size_t count = width * height;
    float *luma = (float *)malloc(count * 2 * sizeof(float));
    if (!luma) return;
    float *workPlane = luma + count;
    hdr_fill_luma(work, luma, width, height);
    if (params->noise_luminance > 0.0f) {
        float *coverage = (float *)malloc(count * sizeof(float));
        if (coverage) {
            for (size_t i = 0; i < count; ++i) coverage[i] = work[i * 4 + 3] > 0.0f ? 1.0f : 0.0f;
            double strength = (double)params->noise_luminance / 100.0;
            double sigma = fmax(1.0e-6, hdr_noise_sigma(luma, coverage, width, height));
            double h = sigma * (0.2 + 1.1 * strength) * 0.95;
            int search = (int)lround(fmin(7.0, fmax(3.0, 7.0 * (params->render_scale > 0.0f ? params->render_scale : 1.0))));
            int patch = params->render_scale < 0.5f ? 1 : 2;
            int done = adjust_nonlocal_means_luma(luma, coverage, workPlane, width, height, search, patch, h, sigma * 0.7);
            if (done) {
                for (size_t i = 0; i < count; ++i) {
                    float *p = work + i * 4;
                    float alpha = p[3];
                    if (!(alpha > 0.0f)) continue;
                    float r, g, b;
                    straight_rgb(p, alpha, &r, &g, &b);
                    scale_luminance(&r, &g, &b, workPlane[i]);
                    write_premul(p, r, g, b, alpha);
                    luma[i] = workPlane[i];
                }
            }
            free(coverage);
        }
    }
    if (params->noise_color > 0.0f) {
        float *planes = (float *)malloc(count * 6 * sizeof(float));
        if (planes) {
            float *red = planes, *blue = planes + count, *weight = planes + 2 * count;
            float *redBlur = planes + 3 * count, *blueBlur = planes + 4 * count, *weightBlur = planes + 5 * count;
            for (size_t i = 0; i < count; ++i) {
                const float *p = work + i * 4;
                float alpha = p[3];
                if (!(alpha > 0.0f)) {
                    red[i] = blue[i] = weight[i] = 0.0f;
                    continue;
                }
                float r, g, b;
                straight_rgb(p, alpha, &r, &g, &b);
                float yLin = rec709(r, g, b);
                red[i] = (r - yLin) * alpha;
                blue[i] = (b - yLin) * alpha;
                weight[i] = alpha;
            }
            double strength = (double)params->noise_color / 100.0;
            int radius = hdr_effects_radius(1.5 + strength * 4.0, params->render_scale);
            if (hdr_box_blur_plane(red, redBlur, width, height, radius) && hdr_box_blur_plane(blue, blueBlur, width, height, radius)
                && hdr_box_blur_plane(weight, weightBlur, width, height, radius)) {
                for (size_t i = 0; i < count; ++i) {
                    if (weightBlur[i] > 1e-6f) {
                        redBlur[i] /= weightBlur[i];
                        blueBlur[i] /= weightBlur[i];
                    }
                }
                size_t reach = (size_t)radius;
                for (size_t y = 0; y < height; ++y) {
                    size_t up = y >= reach ? y - reach : 0;
                    size_t down = y + reach < height ? y + reach : height - 1;
                    for (size_t x = 0; x < width; ++x) {
                        float *p = work + (y * width + x) * 4;
                        float alpha = p[3];
                        if (!(alpha > 0.0f)) continue;
                        size_t index = y * width + x;
                        size_t left = x >= reach ? x - reach : 0;
                        size_t right = x + reach < width ? x + reach : width - 1;
                        float dx = fabsf(redBlur[y * width + right] - redBlur[y * width + left])
                            + fabsf(blueBlur[y * width + right] - blueBlur[y * width + left]);
                        float dy = fabsf(redBlur[down * width + x] - redBlur[up * width + x])
                            + fabsf(blueBlur[down * width + x] - blueBlur[up * width + x]);
                        float blend = (float)(strength * 0.5);
                        blend *= (1.0f - 0.5f * fminf(1.0f, (dx + dy) * 3.0f));
                        float r, g, b;
                        straight_rgb(p, alpha, &r, &g, &b);
                        float yLin = rec709(r, g, b);
                        r = yLin + (r - yLin) + (redBlur[index] - (r - yLin)) * blend;
                        b = yLin + (b - yLin) + (blueBlur[index] - (b - yLin)) * blend;
                        g = (yLin - 0.2126f * r - 0.0722f * b) / 0.7152f;
                        write_premul(p, r, g, b, alpha);
                        luma[index] = rec709(r, g, b);
                    }
                }
            }
            free(planes);
        }
    }
    if (params->sharpen_amount > 0.0f) {
        double base = 0.5 + ((double)params->sharpen_radius / 100.0) * 2.5;
        int radius = hdr_effects_radius(base, 1.0);
        if (hdr_box_blur_plane(luma, workPlane, width, height, radius)) {
            float amount = params->sharpen_amount / 100.0f;
            float detailMix = 0.25f;
            for (size_t y = 0; y < height; ++y) {
                for (size_t x = 0; x < width; ++x) {
                    float *p = work + (y * width + x) * 4;
                    float alpha = p[3];
                    if (!(alpha > 0.0f)) continue;
                    size_t index = y * width + x;
                    float high = luma[index] - workPlane[index];
                    float sharpened = luma[index] + high * amount * 1.9f * (0.5f + detailMix);
                    float r, g, b;
                    straight_rgb(p, alpha, &r, &g, &b);
                    scale_luminance(&r, &g, &b, sharpened);
                    write_premul(p, r, g, b, alpha);
                }
            }
        }
    }
    free(luma);
}

void camera_raw_hdr_grade(uint16_t *rgba, size_t stride, size_t width, size_t height,
                          const CameraRawHDRGradeParams *params) {
    if (!rgba || !params || width == 0 || height == 0) return;

    size_t count = width * height;
    float *work = (float *)malloc(count * 4 * sizeof(float));
    float *histScratch = (float *)malloc(4096 * sizeof(float));
    if (!work || !histScratch) {
        free(work);
        free(histScratch);
        return;
    }

    hdr_rows(height, ^(size_t y0, size_t y1) {
        for (size_t y = y0; y < y1; ++y) {
            const uint16_t *row = (const uint16_t *)((const uint8_t *)rgba + y * stride);
            for (size_t x = 0; x < width; ++x) {
                const uint16_t *src = row + x * 4;
                float *dst = work + (y * width + x) * 4;
                float alpha = deep_half_float(src[3]);
                if (!(alpha > 0.0f) || !isfinite(alpha)) {
                    dst[0] = dst[1] = dst[2] = dst[3] = 0.0f;
                    continue;
                }
                float inv = 1.0f / safe_alpha(alpha);
                for (int c = 0; c < 3; ++c) {
                    float enc = deep_half_float(src[c]) * inv;
                    if (!isfinite(enc)) enc = 0.0f;
                    float lin = deep_extended_linear(enc);
                    if (!isfinite(lin)) lin = 0.0f;
                    dst[c] = lin * alpha;
                }
                dst[3] = alpha;
            }
        }
    });

    if (fabsf(params->exposure_stops) > 1e-8f) hdr_stage_exposure(work, width, height, params->exposure_stops);
    if (params->has_white_balance) hdr_stage_matrix(work, width, height, params->white_balance);
    if (params->has_calibration) hdr_stage_matrix(work, width, height, params->calibration);

    float pivotLog = 0.0f;
    if (fabsf(params->contrast) > 1e-8f) {
        pivotLog = weighted_median_log2(work, width, height, histScratch);
        hdr_stage_contrast(work, width, height, params->contrast, histScratch);
    }
    if (fabsf(params->highlights) > 1e-8f) hdr_stage_highlights(work, width, height, params->highlights, pivotLog);

    if (fabsf(params->whites) > 1e-8f) hdr_stage_whites(work, width, height, params->whites);
    if (fabsf(params->blacks) > 1e-8f) hdr_stage_blacks(work, width, height, params->blacks);

    if (fabsf(params->shadows) > 1e-8f) {
        if (params->shadows_coefficients) hdr_stage_shadows_guided(work, width, height, params);
        else hdr_stage_shadows_global(work, width, height, params->shadows);
    }

    if (fabsf(params->saturation) > 1e-8f) {
        for (size_t i = 0; i < count; ++i) {
            float *p = work + i * 4;
            if (!(p[3] > 0.0f)) continue;
            float r, g, b;
            straight_rgb(p, p[3], &r, &g, &b);
            apply_chroma_scale(&r, &g, &b, params->saturation / 100.0f);
            write_premul(p, r, g, b, p[3]);
        }
    }
    if (fabsf(params->vibrance) > 1e-8f) {
        for (size_t i = 0; i < count; ++i) {
            float *p = work + i * 4;
            if (!(p[3] > 0.0f)) continue;
            float r, g, b;
            straight_rgb(p, p[3], &r, &g, &b);
            apply_vibrance(&r, &g, &b, params->vibrance);
            write_premul(p, r, g, b, p[3]);
        }
    }

    if (params->has_curve) hdr_stage_curves(work, width, height, params);

    if (fabsf(params->refine_saturation) > 1e-8f) {
        const float *tone = params->has_curve ? params->curve_tone : NULL;
        for (size_t i = 0; i < count; ++i) {
            float *p = work + i * 4;
            if (!(p[3] > 0.0f)) continue;
            float r, g, b;
            straight_rgb(p, p[3], &r, &g, &b);
            apply_refine_saturation(&r, &g, &b, params->refine_saturation, tone);
            write_premul(p, r, g, b, p[3]);
        }
    }

    if (params->has_mixer) hdr_stage_mixer(work, width, height, params);
    if (params->point_color_count > 0) hdr_stage_point_colors(work, width, height, params);
    if (params->has_grading) hdr_stage_color_grading(work, width, height, params);
    hdr_stage_shadow_tint(work, width, height, params->shadow_tint);

    if (fabsf(params->texture) > 1e-8f || fabsf(params->clarity) > 1e-8f) {
        hdr_stage_texture_clarity(work, width, height, params);
    }
    if (fabsf(params->dehaze) > 1e-8f) hdr_stage_dehaze(work, width, height, params->dehaze, histScratch);
    if (params->glow > 0.0f) hdr_stage_glow(work, width, height, params);
    if (fabsf(params->vignette_amount) > 1e-8f) hdr_stage_vignette(work, width, height, params);
    if (params->grain_amount > 0.0f) hdr_stage_grain(work, width, height, params);
    if (params->sharpen_amount > 0.0f || params->noise_luminance > 0.0f || params->noise_color > 0.0f) {
        hdr_stage_detail(work, width, height, params);
    }

    hdr_rows(height, ^(size_t y0, size_t y1) {
        for (size_t y = y0; y < y1; ++y) {
            uint16_t *row = (uint16_t *)((uint8_t *)rgba + y * stride);
            for (size_t x = 0; x < width; ++x) {
                uint16_t *dst = row + x * 4;
                const uint16_t *src = dst;
                float alpha = deep_half_float(src[3]);
                if (!(alpha > 0.0f)) continue;
                const float *p = work + (y * width + x) * 4;
                float a = p[3];
                float inv = 1.0f / safe_alpha(a);
                for (int c = 0; c < 3; ++c) {
                    float straight = p[c] * inv;
                    float enc = deep_extended_encoded(straight);
                    dst[c] = deep_float_half(enc * a);
                }
                dst[3] = deep_float_half(a);
            }
        }
    });

    free(histScratch);
    free(work);
}