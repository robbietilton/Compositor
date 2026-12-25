// Camera Raw's pixel kernels, compiled twice by AdjustPixels.c: for 8-bit pixels, and as `…_16` for a 16-bit layer's. The
// colors are worked on as floating point either way; only reading and writing a pixel differs. The includer defines
// CR_PIXEL (a channel's type), CR_FULL (its largest value) and CR_NAME.
// `rgba` is the first byte of the pixels and `stride` a row's length in bytes, whichever the depth.

#define CR_ROW(rgba, y) ((CR_PIXEL *)((uint8_t *)(rgba) + (y) * stride))

// Each level a channel can have, in linear light.
static const double *CR_NAME(decoded)(void) {
    static double levels[CR_FULL + 1];
    static dispatch_once_t once;
    dispatch_once(&once, ^{ for (int i = 0; i <= CR_FULL; ++i) levels[i] = srgb_decode(i / (double)CR_FULL); });
    return levels;
}

static void CR_NAME(write_pixel)(CR_PIXEL *p, double r, double g, double b, double alpha) {
    p[0] = (CR_PIXEL)fmin(alpha, fmax(0.0, round(r * alpha)));
    p[1] = (CR_PIXEL)fmin(alpha, fmax(0.0, round(g * alpha)));
    p[2] = (CR_PIXEL)fmin(alpha, fmax(0.0, round(b * alpha)));
}

void CR_NAME(adjust_grain)(uint8_t *rgba, size_t width, size_t height, size_t stride, double amount, double size,
                  double roughness, uint32_t seed, double originX, double originY, double unitsPerPixel) {
    if (!(amount > 0) || !(unitsPerPixel > 0)) return;
    if (!(size > 0)) size = 1;
    float strength = (float)(amount > 100 ? 1.0 : amount / 100.0) * 0.35f * 255.0f;
    float rough = (float)(roughness < 0 ? 0.0 : roughness > 100 ? 1.0 : roughness / 100.0);
    uint32_t fineSeed = mix32(seed ^ 0xA511E9B3U);
    // Roughness adds smaller, less regular particles, as in Photoshop, but their size remains
    // proportional to the Size control instead of collapsing to fixed one-pixel noise.
    double detailSize = fmax(0.5, size * 0.35);
    in_bands(height, ^(size_t first, size_t last) { for (size_t y = first; y < last; y++) {
        double v = originY + ((double)y + 0.5) * unitsPerPixel;
        CR_PIXEL *p = CR_ROW(rgba, y);
        for (size_t x = 0; x < width; x++, p += 4) {
            unsigned a = p[3];
            if (a == 0) continue;
            double u = originX + ((double)x + 0.5) * unitsPerPixel;
            float smooth = grain_field(u, v, size, seed);
            float fine = grain_field(u, v, detailSize, fineSeed);
            float noise = smooth + (fine - smooth) * rough;
            float unpremultiply = 255.0f / (float)a;
            float r = p[0] * unpremultiply, g = p[1] * unpremultiply, b = p[2] * unpremultiply;
            float level = (0.2126f * r + 0.7152f * g + 0.0722f * b) / 255.0f;
            if (level > 1) level = 1;
            // Film grain shows most in the midtones.
            float delta = noise * strength * (0.4f + 2.4f * level * (1.0f - level));
            float coverage = (float)a / 255.0f;
            p[0] = (CR_PIXEL)(clamp255(r + delta) * coverage + 0.5f);
            p[1] = (CR_PIXEL)(clamp255(g + delta) * coverage + 0.5f);
            p[2] = (CR_PIXEL)(clamp255(b + delta) * coverage + 0.5f);
        }
    } });
}

void CR_NAME(camera_raw_statistics)(const uint8_t *rgba, size_t width, size_t height, size_t stride, double *out) {
    enum { bands = 32 };
    double sums[bands][4];
    memset(sums, 0, sizeof sums);
    double (*parts)[4] = sums;
    const double *decode = CR_NAME(decoded)();
    size_t rows = (height + bands - 1) / bands;
    dispatch_apply(bands, DISPATCH_APPLY_AUTO, ^(size_t band) {
        double brightest = 0, luminance = 0, logBrightest = 0, weight = 0;
        size_t end = (band + 1) * rows < height ? (band + 1) * rows : height;
        for (size_t y = band * rows; y < end; ++y) {
            const CR_PIXEL *row = CR_ROW(rgba, y);
            for (size_t x = 0; x < width; ++x) {
                const CR_PIXEL *p = row + x * 4;
                double alpha = p[3];
                if (!alpha) continue;
                double r, g, b;
                if (p[3] == CR_FULL) { r = decode[p[0]]; g = decode[p[1]]; b = decode[p[2]]; }
                else { r = srgb_decode(fmin(1.0, p[0] / alpha)); g = srgb_decode(fmin(1.0, p[1] / alpha)); b = srgb_decode(fmin(1.0, p[2] / alpha)); }
                double top = fmax(r, fmax(g, b)), w = alpha / (double)CR_FULL;
                brightest += w * top;
                luminance += w * rec709(r, g, b);
                logBrightest += w * log(top + 3e-4);
                weight += w;
            }
        }
        parts[band][0] = brightest; parts[band][1] = luminance; parts[band][2] = logBrightest; parts[band][3] = weight;
    });
    double brightest = 0, luminance = 0, logBrightest = 0, weight = 0;
    for (int band = 0; band < bands; ++band) {
        brightest += sums[band][0]; luminance += sums[band][1]; logBrightest += sums[band][2]; weight += sums[band][3];
    }
    if (weight <= 0) { out[0] = out[1] = out[2] = 0.5; return; }
    out[0] = srgb_encode(brightest / weight);
    out[1] = srgb_encode(luminance / weight);
    out[2] = srgb_encode(exp(logBrightest / weight) - 3e-4);
}

void CR_NAME(adjust_camera_raw)(uint8_t *rgba, size_t width, size_t height, size_t stride, const float *table, int grid,
                       int clipping) {
    in_bands(height, ^(size_t first, size_t last) { for (size_t y = first; y < last; ++y) {
        CR_PIXEL *row = CR_ROW(rgba, y);
        for (size_t x = 0; x < width; ++x) {
            CR_PIXEL *p = row + x * 4;
            double alpha = p[3];
            if (!alpha) continue;
            double r = fmin(255.0, p[0] * 255.0 / alpha) / 255.0;
            double g = fmin(255.0, p[1] * 255.0 / alpha) / 255.0;
            double b = fmin(255.0, p[2] * 255.0 / alpha) / 255.0;
            if (table) composed_lookup(table, grid, &r, &g, &b);
            if (clipping == 1) {
                int rc = r >= 254.5 / 255.0, gc = g >= 254.5 / 255.0, bc = b >= 254.5 / 255.0;
                r = rc ? 1 : 0;
                g = gc ? 1 : 0;
                b = bc ? 1 : 0;
            } else if (clipping == 2) {
                int rc = r <= 0.5 / 255.0, gc = g <= 0.5 / 255.0, bc = b <= 0.5 / 255.0;
                if (rc || gc || bc) {
                    r = rc ? 0 : 1;
                    g = gc ? 0 : 1;
                    b = bc ? 0 : 1;
                } else {
                    r = g = b = 1;
                }
            }
            CR_NAME(write_pixel)(p, r, g, b, alpha);
        }
    } });
}

// Camera Raw's Shadows, as Photoshop's Camera Raw Filter adapts it to the picture: a dark region is lifted (or, below
// zero, deepened) by how far its level sits under the picture's reference brightness, and the texture within it is
// stretched more above that level than below. The region's level is an edge-aware smoothing of log2 luminance (He's
// fast guided filter, worked on a copy about 384 pixels on its short side, so a preview and the full picture agree);
// the reference is the mean linear luminance of the pixels that differ from a neighbor, as Photoshop leaves perfectly
// flat areas out. `coefficients` are the lift Δ, the gain above and the gain below, each over K rows by x columns
// (x the region's level against the reference, K the reference, both log2), fitted to Photoshop's renders.
// Color keeps its proportions.
//
// `shown` is the picture at 8 bits: the pixels themselves, or for a 16-bit layer its 8-bit copy, taken through the same
// stages before this one. Which pixels are textured is told from it, as it was for the fit and is for the preview: told
// from 16 bits, or rounded any other way, smooth walls fall on the other side, the reference moves, and the layer comes
// out lighter or darker than its preview.
void CR_NAME(adjust_camera_raw_shadows)(uint8_t *rgba, size_t width, size_t height, size_t stride, const float *coefficients,
                               int xCount, float xLow, float xStep, int kCount, float kLow, float kStep,
                               const uint8_t *shown, size_t shownStride) {
    if (!width || !height || xCount < 2 || kCount < 1) return;
    const double floorY = 1.0 / 8192;
    const double *decode = CR_NAME(decoded)();
    // The reference: textured pixels, those differing from a neighbor; every pixel if none do.
    enum { bands = 32 };
    double sums[bands][4];
    memset(sums, 0, sizeof sums);
    double (*parts)[4] = sums;
    size_t rows = (height + bands - 1) / bands;
    dispatch_apply(bands, DISPATCH_APPLY_AUTO, ^(size_t band) {
        double total = 0, count = 0, all = 0, allCount = 0;
        size_t start = band * rows, end = start + rows < height ? start + rows : height;
        for (size_t y = start; y < end; ++y) {
            const CR_PIXEL *row = CR_ROW(rgba, y);
            for (size_t x = 0; x < width; ++x) {
                const CR_PIXEL *p = row + x * 4;
                if (!p[3]) continue;
                double alpha = p[3];
                double r = p[3] == CR_FULL ? decode[p[0]] : srgb_decode(fmin(1.0, p[0] / alpha));
                double g = p[3] == CR_FULL ? decode[p[1]] : srgb_decode(fmin(1.0, p[1] / alpha));
                double b = p[3] == CR_FULL ? decode[p[2]] : srgb_decode(fmin(1.0, p[2] / alpha));
                double luminance = rec709(r, g, b);
                all += luminance; allCount += 1;
                const uint8_t *q = shown + y * shownStride + x * 4;
                uint8_t v = q[1];
                int textured = (x > 0 && q[-4 + 1] != v) || (x + 1 < width && q[4 + 1] != v)
                    || (y > 0 && (q - shownStride)[1] != v) || (y + 1 < height && (q + shownStride)[1] != v);
                if (textured) { total += luminance; count += 1; }
            }
        }
        parts[band][0] = total; parts[band][1] = count; parts[band][2] = all; parts[band][3] = allCount;
    });
    double total = 0, count = 0, all = 0, allCount = 0;
    for (int band = 0; band < bands; ++band) { total += sums[band][0]; count += sums[band][1]; all += sums[band][2]; allCount += sums[band][3]; }
    double key = log2(fmax(floorY, count > 0 ? total / count : allCount > 0 ? all / allCount : 0.18));

    // The smoothing's coefficients, on the small copy.
    size_t shortSide = width < height ? width : height;
    size_t scale = shortSide / 384 > 1 ? shortSide / 384 : 1;
    size_t lw = (width + scale - 1) / scale, lh = (height + scale - 1) / scale, cells = lw * lh;
    float *low = calloc(cells, sizeof(float)), *weight = calloc(cells, sizeof(float));
    float *mean = malloc(cells * sizeof(float)), *square = malloc(cells * sizeof(float));
    float *a = malloc(cells * sizeof(float)), *b = malloc(cells * sizeof(float));
    int ok = low && weight && mean && square && a && b;
    if (ok) {
        // A band is whole rows of the copy, so no two add to the same one.
        in_bands(lh, ^(size_t first, size_t last) { for (size_t y = first * scale; y < last * scale && y < height; ++y) {
            const CR_PIXEL *row = CR_ROW(rgba, y);
            float *lowRow = low + (y / scale) * lw, *weightRow = weight + (y / scale) * lw;
            for (size_t x = 0; x < width; ++x) {
                const CR_PIXEL *p = row + x * 4;
                if (!p[3]) continue;
                double alpha = p[3];
                double r = p[3] == CR_FULL ? decode[p[0]] : srgb_decode(fmin(1.0, p[0] / alpha));
                double g = p[3] == CR_FULL ? decode[p[1]] : srgb_decode(fmin(1.0, p[1] / alpha));
                double bl = p[3] == CR_FULL ? decode[p[2]] : srgb_decode(fmin(1.0, p[2] / alpha));
                lowRow[x / scale] += (float)log2(fmax(floorY, rec709(r, g, bl)));
                weightRow[x / scale] += 1;
            }
        } });
        for (size_t i = 0; i < cells; ++i) low[i] = weight[i] > 0 ? low[i] / weight[i] : (float)key;
        size_t lowShort = lw < lh ? lw : lh;
        int radius = (int)lround(0.25 * lowShort);
        if (radius < 1) radius = 1;
        const float epsilon = 1.5f;
        ok = box_mean_plane(low, mean, lw, lh, radius);
        if (ok) {
            for (size_t i = 0; i < cells; ++i) a[i] = low[i] * low[i];
            ok = box_mean_plane(a, square, lw, lh, radius);
        }
        if (ok) {
            for (size_t i = 0; i < cells; ++i) {
                float variance = fmaxf(0, square[i] - mean[i] * mean[i]);
                a[i] = variance / (variance + epsilon);
                b[i] = mean[i] - a[i] * mean[i];
            }
            ok = box_mean_plane(a, mean, lw, lh, radius) && box_mean_plane(b, square, lw, lh, radius);
        }
    }
    if (ok) {
        const float *ma = mean, *mb = square;
        size_t plane = (size_t)xCount * (size_t)kCount;
        // The reference picks one pair of K rows for the whole picture.
        double kp = fmin(kCount - 1, fmax(0, (key - kLow) / kStep));
        int k0 = (int)kp < kCount - 1 ? (int)kp : kCount - 1, k1 = k0 + 1 < kCount ? k0 + 1 : k0;
        double kt = kp - k0;
        in_bands(height, ^(size_t first, size_t last) { for (size_t y = first; y < last; ++y) {
            double fy = fmin(lh - 1, fmax(0, (y + 0.5) / scale - 0.5));
            size_t y0 = (size_t)fy, y1 = y0 + 1 < lh ? y0 + 1 : y0;
            double ty = fy - y0;
            CR_PIXEL *row = CR_ROW(rgba, y);
            for (size_t x = 0; x < width; ++x) {
                CR_PIXEL *p = row + x * 4;
                double alpha = p[3];
                if (!alpha) continue;
                double r = p[3] == CR_FULL ? decode[p[0]] : srgb_decode(fmin(1.0, p[0] / alpha));
                double g = p[3] == CR_FULL ? decode[p[1]] : srgb_decode(fmin(1.0, p[1] / alpha));
                double bl = p[3] == CR_FULL ? decode[p[2]] : srgb_decode(fmin(1.0, p[2] / alpha));
                double luminance = rec709(r, g, bl);
                if (luminance <= floorY) continue;
                double fx = fmin(lw - 1, fmax(0, (x + 0.5) / scale - 0.5));
                size_t x0 = (size_t)fx, x1 = x0 + 1 < lw ? x0 + 1 : x0;
                double tx = fx - x0;
                double sa = (ma[y0 * lw + x0] * (1 - tx) + ma[y0 * lw + x1] * tx) * (1 - ty) + (ma[y1 * lw + x0] * (1 - tx) + ma[y1 * lw + x1] * tx) * ty;
                double sb = (mb[y0 * lw + x0] * (1 - tx) + mb[y0 * lw + x1] * tx) * (1 - ty) + (mb[y1 * lw + x0] * (1 - tx) + mb[y1 * lw + x1] * tx) * ty;
                double level = log2(luminance), region = sa * level + sb, detail = level - region;
                double xp = fmin(xCount - 1, fmax(0, (region - key - xLow) / xStep));
                int x0c = (int)xp < xCount - 1 ? (int)xp : xCount - 2;
                double xt = xp - x0c;
                double term[3];
                for (int t = 0; t < 3; ++t) {
                    const float *c = coefficients + t * plane;
                    double row0 = c[k0 * xCount + x0c] * (1 - xt) + c[k0 * xCount + x0c + 1] * xt;
                    double row1 = c[k1 * xCount + x0c] * (1 - xt) + c[k1 * xCount + x0c + 1] * xt;
                    term[t] = row0 * (1 - kt) + row1 * kt;
                }
                double lift = term[0] + term[1] * fmax(detail, 0) + term[2] * fmin(detail, 0);
                double gain = exp2(lift);
                CR_NAME(write_pixel)(p, srgb_encode(r * gain), srgb_encode(g * gain), srgb_encode(bl * gain), alpha);
            }
        } });
    }
    free(low); free(weight); free(mean); free(square); free(a); free(b);
}

// The picture's haze color for Dehaze: the mean of its brightest one percent of pixels by luminance. A picture of
// one color is all haze, so Dehaze leaves it be, as Photoshop's does.
static void CR_NAME(dehaze_haze)(const uint8_t *rgba, size_t width, size_t height, size_t stride, double haze[3]) {
    enum { bands = 32 };
    double (*histograms)[256] = calloc(bands, sizeof *histograms);
    haze[0] = haze[1] = haze[2] = 1;
    if (!histograms) return;
    size_t rows = (height + bands - 1) / bands;
    dispatch_apply(bands, DISPATCH_APPLY_AUTO, ^(size_t band) {
        size_t end = (band + 1) * rows < height ? (band + 1) * rows : height;
        for (size_t y = band * rows; y < end; ++y) {
            const CR_PIXEL *row = CR_ROW(rgba, y);
            for (size_t x = 0; x < width; ++x) {
                const CR_PIXEL *p = row + x * 4;
                if (!p[3]) continue;
                int level = (int)lround(255 * rec709(fmin(1.0, (double)p[0] / p[3]), fmin(1.0, (double)p[1] / p[3]), fmin(1.0, (double)p[2] / p[3])));
                histograms[band][level] += p[3] / (double)CR_FULL;
            }
        }
    });
    double histogram[256] = {0};
    for (int band = 0; band < bands; ++band) for (int i = 0; i < 256; ++i) histogram[i] += histograms[band][i];
    free(histograms);
    double total = 0;
    for (int i = 0; i < 256; ++i) total += histogram[i];
    int threshold = 255;
    for (double above = 0; threshold > 0 && above + histogram[threshold] < total * 0.01; --threshold) above += histogram[threshold];
    const int brightest = threshold;
    double sums[bands][4];
    memset(sums, 0, sizeof sums);
    double (*parts)[4] = sums;
    dispatch_apply(bands, DISPATCH_APPLY_AUTO, ^(size_t band) {
        size_t end = (band + 1) * rows < height ? (band + 1) * rows : height;
        double sum[4] = {0, 0, 0, 0};
        for (size_t y = band * rows; y < end; ++y) {
            const CR_PIXEL *row = CR_ROW(rgba, y);
            for (size_t x = 0; x < width; ++x) {
                const CR_PIXEL *p = row + x * 4;
                if (!p[3]) continue;
                double c[3] = {fmin(1.0, (double)p[0] / p[3]), fmin(1.0, (double)p[1] / p[3]), fmin(1.0, (double)p[2] / p[3])};
                if (lround(255 * rec709(c[0], c[1], c[2])) < brightest) continue;
                for (int k = 0; k < 3; ++k) sum[k] += c[k] * p[3];
                sum[3] += p[3];
            }
        }
        memcpy(parts[band], sum, sizeof sum);
    });
    double sum[4] = {0, 0, 0, 0};
    for (int band = 0; band < bands; ++band) for (int k = 0; k < 4; ++k) sum[k] += sums[band][k];
    if (sum[3] > 0) for (int k = 0; k < 3; ++k) haze[k] = sum[k] / sum[3];
}

void CR_NAME(adjust_camera_raw_effects)(uint8_t *rgba, size_t width, size_t height, size_t stride,
                               double texture, double clarity, double dehaze,
                               double glow, int glowStyle, double glowRange, double glowSpread, double glowWarmth,
                               double vignetteAmount, double vignetteMidpoint, double vignetteRoundness,
                               double vignetteFeather, double vignetteHighlights, int vignetteStyle,
                               double scale) {
    if (width == 0 || height == 0) return;
    if (texture == 0 && clarity == 0 && dehaze == 0 && !(glow > 0) && vignetteAmount == 0) return;
    size_t count = width * height;
    float *luma = NULL, *fine = NULL, *coarse = NULL, *glowPlane = NULL;
    int glowRadius = 1;
    int failed = 0;
    if (texture != 0 || clarity != 0 || glow > 0) {
        luma = malloc(count * sizeof(float));
        if (!luma) return;
        in_bands(height, ^(size_t first, size_t last) { for (size_t y = first; y < last; ++y) {
            CR_PIXEL *row = CR_ROW(rgba, y);
            for (size_t x = 0; x < width; ++x) {
                CR_PIXEL *p = row + x * 4;
                double alpha = p[3];
                if (!alpha) { luma[y * width + x] = 0; continue; }
                double r = fmin(1.0, p[0] / alpha);
                double g = fmin(1.0, p[1] / alpha);
                double b = fmin(1.0, p[2] / alpha);
                luma[y * width + x] = (float)rec709(r, g, b);
            }
        } });
        // Radii in proportion to the picture, as fitted to Photoshop's on 1456-pixel-wide photos (8 and 32 there), so
        // a downscaled preview matches the full-size result.
        double side = (double)(width > height ? width : height);
        if (texture != 0) {
            fine = malloc(count * sizeof(float));
            int radius = (int)fmax(1, lround(side * 8 / 1456));
            if (!fine || !guided_filter_plane(luma, fine, width, height, radius, 0.01f)) failed = 1;
        }
        if (!failed && clarity != 0) {
            coarse = malloc(count * sizeof(float));
            int radius = (int)fmax(2, lround(side * 32 / 1456));
            if (!coarse || !guided_filter_plane(luma, coarse, width, height, radius, 0.01f)) failed = 1;
        }
        if (!failed && glow > 0) {
            double spread = glowSpread / 100.0;
            double base = glowStyle == 1 ? 2.0 : 5.0;
            double widened = base * (1.0 + spread);
            if (widened < 1) widened = 1;
            glowRadius = effects_radius(widened, scale);
            float threshold = (float)(0.55 + 0.4 * (glowRange / 100.0));
            glowPlane = malloc(count * sizeof(float));
            float *source = malloc(count * sizeof(float));
            if (!glowPlane || !source) failed = 1;
            else {
                float denom = 1.0f - threshold;
                if (denom < 0.05f) denom = 0.05f;
                in_bands(count, ^(size_t first, size_t last) { for (size_t i = first; i < last; ++i) {
                    float t = (luma[i] - threshold) / denom;
                    if (t < 0) t = 0;
                    if (t > 1) t = 1;
                    source[i] = t;
                } });
                failed = !box_blur_plane(source, glowPlane, width, height, glowRadius);
            }
            free(source);
        }
    }
    if (failed) {
        free(luma); free(fine); free(coarse); free(glowPlane);
        return;
    }
    double hazeColor[3] = {1, 1, 1};
    if (dehaze != 0) CR_NAME(dehaze_haze)(rgba, width, height, stride, hazeColor);
    const double *haze = hazeColor;
    double warmth = glowWarmth / 100.0;
    double glowRed, glowGreen, glowBlue, glowGain;
    if (glowStyle == 2) {
        // Halation's fringe is red. Warmth pushes it further that way, rather than toward yellow or blue.
        glowRed = 1;
        glowGreen = 0.35 - 0.3 * warmth;
        glowBlue = 0.2 - 0.2 * warmth;
        glowGain = 1;
    } else {
        glowRed = 0.75 + 0.25 * warmth;
        glowGreen = 0.6 + 0.2 * warmth;
        glowBlue = 0.75 - 0.6 * warmth;
        glowGain = glowStyle == 1 ? 1.4 : 1;
    }
    in_bands(height, ^(size_t first, size_t last) { for (size_t y = first; y < last; ++y) {
        CR_PIXEL *row = CR_ROW(rgba, y);
        for (size_t x = 0; x < width; ++x) {
            CR_PIXEL *p = row + x * 4;
            double alpha = p[3];
            if (!alpha) continue;
            size_t index = y * width + x;
            double r = fmin(1.0, p[0] / alpha);
            double g = fmin(1.0, p[1] / alpha);
            double b = fmin(1.0, p[2] / alpha);
            if (fine || coarse) {
                double tone = rec709(r, g, b);
                double detail = 0;
                if (fine) detail += (texture / 100.0) * (texture > 0 ? 0.6 : 0.5) * (tone - fine[index]);
                if (coarse) detail += (clarity / 100.0) * (clarity > 0 ? 0.85 : 0.5) * (tone - coarse[index]);
                if (detail != 0) scale_luminance(&r, &g, &b, camera_clamp(tone + detail));
            }
            if (dehaze != 0) effects_dehaze(&r, &g, &b, dehaze, haze);
            if (glowPlane && glow > 0) {
                double add = glowPlane[index] * (glow / 100.0) * glowGain;
                r = camera_clamp(r + add * glowRed);
                g = camera_clamp(g + add * glowGreen);
                b = camera_clamp(b + add * glowBlue);
            }
            effects_vignette(&r, &g, &b, x, y, width, height, vignetteAmount, vignetteMidpoint, vignetteRoundness,
                             vignetteFeather, vignetteHighlights, vignetteStyle);
            CR_NAME(write_pixel)(p, r, g, b, alpha);
        }
    } });
    free(luma);
    free(fine);
    free(coarse);
    free(glowPlane);
}

void CR_NAME(adjust_camera_raw_curve_color)(uint8_t *rgba, size_t width, size_t height, size_t stride,
                                   const float *toneLut, const float *redLut, const float *greenLut, const float *blueLut,
                                   double refineSaturation, const float *mixer, int pointCount, const float *points,
                                   const float *grade, double blending, double balance, int visualize,
                                   const float *mixerTable, const float *gradeTable, int grid) {
    in_bands(height, ^(size_t first, size_t last) { for (size_t y = first; y < last; ++y) {
        CR_PIXEL *row = CR_ROW(rgba, y);
        for (size_t x = 0; x < width; ++x) {
            CR_PIXEL *p = row + x * 4;
            double alpha = p[3];
            if (!alpha) continue;
            double r = fmin(1.0, p[0] / alpha), g = fmin(1.0, p[1] / alpha), b = fmin(1.0, p[2] / alpha);
            // The tone curve works on red, green and blue alike, as Photoshop's does, so contrast brings color strength
            // with it. Refine Saturation below zero eases toward changing brightness alone (−100), and above zero adds
            // more color.
            double curvedR = lut_at(toneLut, r), curvedG = lut_at(toneLut, g), curvedB = lut_at(toneLut, b);
            if (refineSaturation < 0) {
                double br = r, bg = g, bb = b;
                scale_luminance(&br, &bg, &bb, lut_at(toneLut, rec709(r, g, b)));
                double k = -refineSaturation;
                curvedR += (br - curvedR) * k; curvedG += (bg - curvedG) * k; curvedB += (bb - curvedB) * k;
            } else if (refineSaturation > 0) {
                double lum = rec709(curvedR, curvedG, curvedB), factor = 1 + refineSaturation;
                curvedR = camera_clamp(lum + (curvedR - lum) * factor);
                curvedG = camera_clamp(lum + (curvedG - lum) * factor);
                curvedB = camera_clamp(lum + (curvedB - lum) * factor);
            }
            r = curvedR; g = curvedG; b = curvedB;
            r = lut_at(redLut, r); g = lut_at(greenLut, g); b = lut_at(blueLut, b);
            if (mixerTable) composed_lookup(mixerTable, grid, &r, &g, &b);
            double h, s, l;
            rgb_to_hsl(r, g, b, &h, &s, &l);
            double sourceHue = h, sourceSat = s, sourceLum = l;
            double hueDelta = 0, satDelta = 0, lumDelta = 0, weightSum = 0;
            for (int i = 0; i < 8; ++i) {
                double dist = circular_distance(h, mixer_centers[i]);
                double w = 1 - dist / (40.0 / 360);
                if (w <= 0) continue;
                hueDelta += mixer[i] * w * (30.0 / 360);
                satDelta += mixer[8 + i] * w;
                lumDelta += mixer[16 + i] * w * 0.25;
                weightSum += w;
            }
            if (weightSum > 1) { hueDelta /= weightSum; satDelta /= weightSum; lumDelta /= weightSum; }
            h += hueDelta; if (h < 0) h += 1; if (h >= 1) h -= 1;
            s = camera_clamp(s * (1 + satDelta));
            l = camera_clamp(l + lumDelta);
            for (int i = 0; i < pointCount; ++i) {
                const float *point = points + i * 9;
                double w = point_weight(h, s, l, point);
                if (w <= 0) continue;
                h += point[3] * w * (30.0 / 360);
                s = camera_clamp(s * (1 + point[4] * w));
                l = camera_clamp(l + point[5] * w * 0.25);
            }
            if (h < 0) h += 1; if (h >= 1) h -= 1;
            hsl_to_rgb(h, s, l, &r, &g, &b);
            if (gradeTable) composed_lookup(gradeTable, grid, &r, &g, &b);
            // Balance moves the crossover between the shadow and highlight wheels. Toward highlights
            // it has to move down, so more of the picture counts as highlight and the shadow wheel
            // loses its hold; the other sign strengthened the shadow tint it was meant to weaken.
            double split = 0.5 - balance * 0.2;
            double reach = 0.12 + blending * 0.38;
            double shadowW = camera_clamp((split + reach - rec709(r, g, b)) / fmax(0.05, reach * 2));
            double highlightW = camera_clamp((rec709(r, g, b) - (split - reach)) / fmax(0.05, reach * 2));
            double midW = camera_clamp(1 - fabs(rec709(r, g, b) - split) / (0.35 + reach));
            double sum = shadowW + midW + highlightW;
            if (sum > 1e-4) { shadowW /= sum; midW /= sum; highlightW /= sum; }
            double weights[4] = {shadowW, midW, highlightW, 1};
            for (int wheel = 0; wheel < 4; ++wheel) {
                double wh = grade[wheel * 3], ws = grade[wheel * 3 + 1], wl = grade[wheel * 3 + 2];
                double w = weights[wheel];
                if (w <= 0 || (ws <= 0 && wl == 0)) continue;
                double cr, cg, cb;
                hsl_to_rgb(wh, 1, 0.5, &cr, &cg, &cb);
                r = camera_clamp(r + (cr - 0.5) * ws * w * 0.85);
                g = camera_clamp(g + (cg - 0.5) * ws * w * 0.85);
                b = camera_clamp(b + (cb - 0.5) * ws * w * 0.85);
                if (wl != 0) scale_luminance(&r, &g, &b, camera_clamp(rec709(r, g, b) + wl * 0.25 * w));
            }
            if (visualize >= 0 && visualize < pointCount && point_weight(sourceHue, sourceSat, sourceLum, points + visualize * 9) <= 0.05) {
                r *= 0.35; g *= 0.35; b *= 0.35;
            }
            CR_NAME(write_pixel)(p, r, g, b, alpha);
        }
    } });
}

void CR_NAME(adjust_camera_raw_detail)(uint8_t *rgba, size_t width, size_t height, size_t stride,
                              double sharpenAmount, double sharpenRadius, double sharpenDetail, double sharpenMasking,
                              double noiseLuminance, double noiseLuminanceDetail, double noiseLuminanceContrast,
                              double noiseColor, double noiseColorDetail, double noiseColorSmoothness, double scale) {
    if (width == 0 || height == 0) return;
    if (sharpenAmount == 0 && noiseLuminance == 0 && noiseColor == 0) return;
    size_t count = width * height;
    float *luma = malloc(count * sizeof(float));
    float *work = malloc(count * sizeof(float));
    if (!luma || !work) { free(luma); free(work); return; }
    in_bands(height, ^(size_t first, size_t last) { for (size_t y = first; y < last; ++y) {
        CR_PIXEL *row = CR_ROW(rgba, y);
        for (size_t x = 0; x < width; ++x) {
            CR_PIXEL *p = row + x * 4;
            double alpha = p[3];
            if (!alpha) { luma[y * width + x] = 0; continue; }
            double r = fmin(1.0, p[0] / alpha), g = fmin(1.0, p[1] / alpha), b = fmin(1.0, p[2] / alpha);
            luma[y * width + x] = (float)rec709(r, g, b);
        }
    } });
    if (noiseLuminance > 0) {
        // Non-local means on the brightness (see `nonlocal_means`), as strong as the noise measured in it: a clean
        // photo is left nearly alone. Detail asks patches to be more alike before they count, so less texture goes
        // with the grain. Smaller previews look nearer and finer, the noise already thinned by their scaling.
        double strength = noiseLuminance / 100.0;
        double preserve = noiseLuminanceDetail / 100.0;
        double contrast = noiseLuminanceContrast / 100.0;
        float *coverage = malloc(count * sizeof(float));
        if (!coverage) { free(luma); free(work); return; }
        in_bands(height, ^(size_t first, size_t last) { for (size_t y = first; y < last; ++y) {
            const CR_PIXEL *row = CR_ROW(rgba, y);
            for (size_t x = 0; x < width; ++x) coverage[y * width + x] = row[x * 4 + 3] / (float)CR_FULL;
        } });
        double sigma = fmax(0.5 / 255.0, noise_sigma(luma, coverage, width, height));
        double h = sigma * (0.2 + 1.1 * strength) * (1.3 - 0.6 * preserve);
        int search = (int)lround(fmin(7, fmax(3, 7 * (scale > 0 ? scale : 1)))), patch = scale < 0.5 ? 1 : 2;
        int done = nonlocal_means(luma, coverage, work, width, height, search, patch, h, sigma * (0.4 + 0.6 * (1 - preserve)));
        free(coverage);
        if (!done) { free(luma); free(work); return; }
        // Contrast puts back some of the local contrast smoothing took, measured on the smoothed brightness, not the grain.
        float *local = contrast != 0 ? malloc(count * sizeof(float)) : NULL;
        if (local && !box_blur_plane(work, local, width, height, effects_radius(2, scale))) { free(local); local = NULL; }
        in_bands(height, ^(size_t first, size_t last) { for (size_t y = first; y < last; ++y) {
            CR_PIXEL *row = CR_ROW(rgba, y);
            for (size_t x = 0; x < width; ++x) {
                CR_PIXEL *p = row + x * 4;
                double alpha = p[3];
                if (!alpha) continue;
                size_t index = y * width + x;
                float target = work[index];
                if (local) target = (float)(target + contrast * 0.5 * (work[index] - local[index]));
                luma[index] = target;
                double r = fmin(1.0, p[0] / alpha), g = fmin(1.0, p[1] / alpha), b = fmin(1.0, p[2] / alpha);
                scale_luminance(&r, &g, &b, target);
                CR_NAME(write_pixel)(p, r, g, b, alpha);
            }
        } });
        free(local);
    }
    if (noiseColor > 0) {
        // Color noise is speckle of random hue over the picture's own color, in blotches a few pixels wide. Each pixel
        // keeps its brightness and takes the color of the area around it: its two color differences from its
        // brightness, red and blue, are blurred and put back over the brightness unchanged. Blurring saturation
        // alone kept every speck's own hue, so the speckle stayed.
        double strength = noiseColor / 100.0;
        int radius = effects_radius(1.5 + strength * 4.0 * (0.5 + noiseColorSmoothness / 100.0), scale);
        float *planes = malloc(count * sizeof(float) * 6);
        if (!planes) { free(luma); free(work); return; }
        // Red and blue differences and coverage, then the same blurred. Each pixel counts by its alpha, so clear
        // pixels add no color of their own and don't pull the colors beside them toward gray.
        float *red = planes, *blue = planes + count, *weight = planes + 2 * count;
        float *redBlur = planes + 3 * count, *blueBlur = planes + 4 * count, *weightBlur = planes + 5 * count;
        in_bands(height, ^(size_t first, size_t last) { for (size_t y = first; y < last; ++y) {
            CR_PIXEL *row = CR_ROW(rgba, y);
            for (size_t x = 0; x < width; ++x) {
                CR_PIXEL *p = row + x * 4;
                size_t index = y * width + x;
                double alpha = p[3];
                if (!alpha) { red[index] = 0; blue[index] = 0; weight[index] = 0; continue; }
                double r = fmin(1.0, p[0] / alpha), g = fmin(1.0, p[1] / alpha), b = fmin(1.0, p[2] / alpha);
                double luminance = rec709(r, g, b), coverage = alpha / (double)CR_FULL;
                red[index] = (float)((r - luminance) * coverage);
                blue[index] = (float)((b - luminance) * coverage);
                weight[index] = (float)coverage;
            }
        } });
        if (!box_blur_plane(red, redBlur, width, height, radius) || !box_blur_plane(blue, blueBlur, width, height, radius)
            || !box_blur_plane(weight, weightBlur, width, height, radius)) {
            free(planes); free(luma); free(work); return;
        }
        in_bands(count, ^(size_t first, size_t last) { for (size_t i = first; i < last; ++i) {
            if (weightBlur[i] > 1e-6f) { redBlur[i] /= weightBlur[i]; blueBlur[i] /= weightBlur[i]; }
        } });
        // Color Detail keeps real color edges: where the smoothed color itself changes across a blur's width. Grain
        // doesn't count, as it did when each pixel was compared with its own blur.
        double preserve = noiseColorDetail / 100.0;
        size_t reach = (size_t)radius;
        in_bands(height, ^(size_t first, size_t last) { for (size_t y = first; y < last; ++y) {
            CR_PIXEL *row = CR_ROW(rgba, y);
            size_t up = y >= reach ? y - reach : 0, down = y + reach < height ? y + reach : height - 1;
            for (size_t x = 0; x < width; ++x) {
                CR_PIXEL *p = row + x * 4;
                double alpha = p[3];
                if (!alpha) continue;
                size_t index = y * width + x;
                size_t left = x >= reach ? x - reach : 0, right = x + reach < width ? x + reach : width - 1;
                double dx = fabs(redBlur[y * width + right] - redBlur[y * width + left]) + fabs(blueBlur[y * width + right] - blueBlur[y * width + left]);
                double dy = fabs(redBlur[down * width + x] - redBlur[up * width + x]) + fabs(blueBlur[down * width + x] - blueBlur[up * width + x]);
                double local = strength * (1.0 - preserve * fmin(1.0, (dx + dy) * 3.0));
                double r = fmin(1.0, p[0] / alpha), g = fmin(1.0, p[1] / alpha), b = fmin(1.0, p[2] / alpha);
                double luminance = rec709(r, g, b);
                double redDiff = (r - luminance) + (redBlur[index] - (r - luminance)) * local;
                double blueDiff = (b - luminance) + (blueBlur[index] - (b - luminance)) * local;
                r = luminance + redDiff;
                b = luminance + blueDiff;
                // Green follows from the brightness kept and the new red and blue.
                g = (luminance - 0.2126 * r - 0.0722 * b) / 0.7152;
                CR_NAME(write_pixel)(p, fmin(1.0, fmax(0.0, r)), fmin(1.0, fmax(0.0, g)), fmin(1.0, fmax(0.0, b)), alpha);
            }
        } });
        free(planes);
    }
    if (sharpenAmount > 0) {
        in_bands(height, ^(size_t first, size_t last) { for (size_t y = first; y < last; ++y) {
            CR_PIXEL *row = CR_ROW(rgba, y);
            for (size_t x = 0; x < width; ++x) {
                CR_PIXEL *p = row + x * 4;
                double alpha = p[3];
                if (!alpha) continue;
                double r = fmin(1.0, p[0] / alpha), g = fmin(1.0, p[1] / alpha), b = fmin(1.0, p[2] / alpha);
                luma[y * width + x] = (float)rec709(r, g, b);
            }
        } });
        int radius = effects_radius(detail_radius(sharpenRadius, scale), 1);
        if (!box_blur_plane(luma, work, width, height, radius)) { free(luma); free(work); return; }
        double amount = sharpenAmount / 100.0;
        double detailMix = sharpenDetail / 100.0;
        double threshold = (sharpenMasking / 100.0) * 0.35;
        in_bands(height, ^(size_t first, size_t last) { for (size_t y = first; y < last; ++y) {
            CR_PIXEL *row = CR_ROW(rgba, y);
            for (size_t x = 0; x < width; ++x) {
                CR_PIXEL *p = row + x * 4;
                double alpha = p[3];
                if (!alpha) continue;
                size_t index = y * width + x;
                float edge = sharpen_edge_at(luma, width, height, x, y, radius);
                // Masking at 0 sharpens everywhere, as in Photoshop; raising it keeps the sharpening to edges.
                double mask = threshold > 0 ? camera_clamp((edge * (0.5 + detailMix) - threshold) / fmax(0.04, 0.35 - threshold * 0.5)) : 1;
                double high = luma[index] - work[index];
                // 1.9 × (0.5 + Detail) is Photoshop's strength: 1.4 at its default Detail of 25, measured on photos.
                double sharpened = camera_clamp(luma[index] + high * amount * mask * 1.9 * (0.5 + detailMix));
                double r = fmin(1.0, p[0] / alpha), g = fmin(1.0, p[1] / alpha), b = fmin(1.0, p[2] / alpha);
                scale_luminance(&r, &g, &b, sharpened);
                CR_NAME(write_pixel)(p, r, g, b, alpha);
            }
        } });
    }
    free(luma);
    free(work);
}

static void CR_NAME(optics_chromatic)(uint8_t *rgba, size_t width, size_t height, size_t stride, double strength) {
    if (strength <= 0) return;
    uint8_t *copy = malloc(height * stride);
    if (!copy) return;
    for (size_t y = 0; y < height; ++y) memcpy(copy + y * stride, rgba + y * stride, width * 4 * sizeof(CR_PIXEL));
    double cx = width * 0.5, cy = height * 0.5;
    double maxR = hypot(cx, cy);
    in_bands(height, ^(size_t first, size_t last) { for (size_t y = first; y < last; ++y) {
        CR_PIXEL *row = CR_ROW(rgba, y);
        const CR_PIXEL *srcRow = CR_ROW(copy, y);
        for (size_t x = 0; x < width; ++x) {
            CR_PIXEL *p = row + x * 4;
            double alpha = p[3];
            if (!alpha) continue;
            double dx = x + 0.5 - cx, dy = y + 0.5 - cy;
            double radial = hypot(dx, dy) / maxR;
            double shift = strength * radial * radial * 2.5;
            int rx = (int)lround(x - shift), bx = (int)lround(x + shift);
            const CR_PIXEL *pr = srcRow + clamped_index(rx, width) * 4;
            const CR_PIXEL *pb = srcRow + clamped_index(bx, width) * 4;
            double g = fmin(1.0, srcRow[x * 4 + 1] / alpha);
            double r = fmin(1.0, pr[0] / fmax(1.0, pr[3]));
            double b = fmin(1.0, pb[2] / fmax(1.0, pb[3]));
            CR_NAME(write_pixel)(p, r, g, b, alpha);
        }
    } });
    free(copy);
}

void CR_NAME(adjust_camera_raw_optics)(uint8_t *rgba, size_t width, size_t height, size_t stride,
                              int removeChromatic, int lensProfile, double profileDistortion, double profileVignetting,
                              double distortionK, double purpleAmount, double purpleHueLow, double purpleHueHigh,
                              double greenAmount, double greenHueLow, double greenHueHigh,
                              double vignetteAmount, double vignetteMidpoint, double scale,
                              const uint8_t *exposureTables, int tableSize) {
    if (width == 0 || height == 0) return;
    double profileVignette = lensProfile ? profileVignetting / 100.0 : 0;
    double vignette = vignetteAmount + profileVignette * 35.0;
    if (distortionK != 0) {
        size_t bytes = height * stride;
        uint8_t *copy = malloc(bytes);
        if (!copy) return;
        memcpy(copy, rgba, bytes);
        CR_NAME(lens_distort)(copy, rgba, width, height, stride, distortionK);
        free(copy);
    }
    if (removeChromatic) CR_NAME(optics_chromatic)(rgba, width, height, stride, 0.45);
    if (purpleAmount == 0 && greenAmount == 0 && vignette == 0) return;
    in_bands(height, ^(size_t first, size_t last) { for (size_t y = first; y < last; ++y) {
        CR_PIXEL *row = CR_ROW(rgba, y);
        for (size_t x = 0; x < width; ++x) {
            CR_PIXEL *p = row + x * 4;
            double alpha = p[3];
            if (!alpha) continue;
            double r = fmin(1.0, p[0] / alpha), g = fmin(1.0, p[1] / alpha), b = fmin(1.0, p[2] / alpha);
            optics_defringe(&r, &g, &b, purpleAmount, purpleHueLow, purpleHueHigh, greenAmount, greenHueLow, greenHueHigh);
            optics_vignette_correct(&r, &g, &b, x, y, width, height, vignette, vignetteMidpoint, exposureTables, tableSize);
            CR_NAME(write_pixel)(p, r, g, b, alpha);
        }
    } });
}

void CR_NAME(adjust_camera_raw_calibration)(uint8_t *rgba, size_t width, size_t height, size_t stride,
                                   double shadowTint, double redHue, double redSaturation,
                                   double greenHue, double greenSaturation, double blueHue, double blueSaturation,
                                   int processVersion) {
    if (width == 0 || height == 0) return;
    double versionScale = processVersion <= 1 ? 0.55 : processVersion == 2 ? 0.65 : processVersion == 3 ? 0.75
        : processVersion == 4 ? 0.85 : processVersion == 5 ? 0.92 : 1.0;
    double tint = shadowTint / 100.0 * versionScale;
    double rh = redHue / 100.0 * (15.0 / 360.0) * versionScale;
    double rs = redSaturation / 100.0 * 0.45 * versionScale;
    double gh = greenHue / 100.0 * (15.0 / 360.0) * versionScale;
    double gs = greenSaturation / 100.0 * 0.45 * versionScale;
    double bh = blueHue / 100.0 * (15.0 / 360.0) * versionScale;
    double bs = blueSaturation / 100.0 * 0.45 * versionScale;
    in_bands(height, ^(size_t first, size_t last) { for (size_t y = first; y < last; ++y) {
        CR_PIXEL *row = CR_ROW(rgba, y);
        for (size_t x = 0; x < width; ++x) {
            CR_PIXEL *p = row + x * 4;
            double alpha = p[3];
            if (!alpha) continue;
            double r = fmin(1.0, p[0] / alpha), g = fmin(1.0, p[1] / alpha), b = fmin(1.0, p[2] / alpha);
            double h, s, l;
            rgb_to_hsl(r, g, b, &h, &s, &l);
            if (l < 0.35 && tint != 0) {
                h += tint * 0.06;
                if (h < 0) h += 1;
                if (h >= 1) h -= 1;
            }
            double maxc = fmax(r, fmax(g, b)), minc = fmin(r, fmin(g, b));
            if (maxc - minc > 1e-5) {
                if (r >= g && r >= b) { h += rh; s = camera_clamp(s * (1 + rs)); }
                else if (g >= r && g >= b) { h += gh; s = camera_clamp(s * (1 + gs)); }
                else { h += bh; s = camera_clamp(s * (1 + bs)); }
                if (h < 0) h += 1;
                if (h >= 1) h -= 1;
            }
            hsl_to_rgb(h, s, l, &r, &g, &b);
            CR_NAME(write_pixel)(p, r, g, b, alpha);
        }
    } });
}

#undef CR_ROW
#undef CR_PIXEL
#undef CR_FULL
#undef CR_NAME
