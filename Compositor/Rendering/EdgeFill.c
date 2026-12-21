#include "EdgeFill.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <float.h>

// Quilt overlapping pieces of the original image outward. Work in coordinates
// along the crop line (u) and out from it (v), with v = 0 the first new pixel.
// Only the overlap is read from earlier pieces. They never become sample sources.
enum { SIDE = 64, OVERLAP = 20, STEP = SIDE - OVERLAP, RADIUS = 54, GRID = 12 };
typedef struct {
    int x, y;
    float uses, structure;
} Source;
typedef struct {
    uint8_t *pixels;
    size_t stride;
    int left, top;
    const uint8_t *excluded;
    int width;
    Source *sources;
    int *grid;
    int count, columns, rows;
    uint32_t state;
} Photo;
typedef struct {
    int x, y, ux, uy, vx, vy, length, depth;
} Side;
typedef struct {
    Source *source;
    float a, b, c, d;
} Sample;

static unsigned pick(Photo *image, unsigned n) {
    uint32_t x = image->state;
    x ^= x << 13; x ^= x >> 17; x ^= x << 5;
    image->state = x;
    return (unsigned)(((uint64_t)x * n) >> 32);
}

static inline uint8_t *pixel(Photo *image, int x, int y) {
    return image->pixels + y * image->stride + (size_t)x * 4;
}

static inline uint8_t *at(Photo *image, Side side, int u, int v) {
    return pixel(image, side.x + side.ux * u + side.vx * v, side.y + side.uy * u + side.vy * v);
}

// Never draw color or texture from an exclusion. The contact line is
// guaranteed clear by edge_fill, so it can anchor the guide in its place.
static const uint8_t *guide_pixel(Photo *image, Side side, int u, int v) {
    if (image->excluded) {
        int x = side.x + side.ux*u + side.vx*v, y = side.y + side.uy*u + side.vy*v;
        if (image->excluded[(size_t)y * image->width + x]) v = -1;
    }
    return at(image, side, u, v);
}

// Every transform fits inside the checked radius, including the bilinear footprint.
static inline void sample(Photo *image, Sample s, int u, int v, float rgb[3]) {
    float x = s.source->x + s.a * (u - SIDE/2) + s.b * (v - SIDE/2);
    float y = s.source->y + s.c * (u - SIDE/2) + s.d * (v - SIDE/2);
    const uint8_t *p = pixel(image, (int)x, (int)y), *q = p + image->stride;
    float fx = x - (int)x, fy = y - (int)y;
    for (int k = 0; k < 3; ++k) {
        float a = p[k] + fx * (p[k+4] - p[k]), b = q[k] + fx * (q[k+4] - q[k]);
        rgb[k] = a + fy * (b - a);
    }
}

// Measure brightness variation as well as color. This keeps sharp texture
// out of a defocused area, and flat patches out of a shower of glass.
typedef struct { float mean[3], square, deviation, detail; int n; } Stats;

static void add(Stats *s, float r, float g, float b) {
    s->mean[0] += r; s->mean[1] += g; s->mean[2] += b;
    float l = (r + 2*g + b) * 0.25f;
    s->square += l*l;
    ++s->n;
}

static void finish(Stats *s) {
    for (int k = 0; k < 3; ++k) s->mean[k] /= s->n;
    float l = (s->mean[0] + 2*s->mean[1] + s->mean[2]) * 0.25f;
    s->detail /= s->n;
    s->deviation = sqrtf(fmaxf(0, s->square / s->n - l*l));
}

static float squared(float x) { return x*x; }

// A high directional gradient concentration indicates a well-defined edge
// (e.g. a window frame). Copying it repeatedly creates parallel bars.
static float structure(Photo *image, int x, int y) {
    float xx = 0, yy = 0, xy = 0;
    for (int i = -32; i <= 32; i += 4) for (int j = -32; j <= 32; j += 4) {
        float dx = pixel(image,x+i+2,y+j)[1] - pixel(image,x+i-2,y+j)[1];
        float dy = pixel(image,x+i,y+j+2)[1] - pixel(image,x+i,y+j-2)[1];
        xx += dx*dx; yy += dy*dy; xy += dx*dy;
    }
    // Look for a line that stays darker or lighter than its neighbors
    // over most of the piece, allowing for a small tilt.
    float strongest = 0;
    for (int i = -32; i <= 32; i += 4) {
        for (int tilt = -1; tilt <= 1; ++tilt) {
            float col = 0, row = 0;
            for (int j = -32; j <= 32; j += 4) {
                int q = i + tilt*j/8;
                float dx = pixel(image,x+q+4,y+j)[1] - pixel(image,x+q-4,y+j)[1];
                float dy = pixel(image,x+j,y+q+4)[1] - pixel(image,x+j,y+q-4)[1];
                col += fminf(1, fmaxf(-1, dx/14));
                row += fminf(1, fmaxf(-1, dy/14));
            }
            strongest = fmaxf(strongest, fmaxf(fabsf(col), fabsf(row)));
        }
    }
    return (squared(xx-yy) + 4*xy*xy) / squared(xx+yy+6000)
         + 0.12f * squared(fmaxf(0, strongest-10));
}

static Sample choose(Photo *image, Side side, int u, int v, int width, int height, Stats guide) {
    int m = u + width/2;
    int x = side.x + side.ux*m - side.vx*RADIUS, y = side.y + side.uy*m - side.vy*RADIUS;
    float lowest = FLT_MAX;
    Sample best = {0};
    for (int i = 0; i < 224; ++i) {
        // Try mostly local samples, leaving room for a better fit elsewhere.
        Source *src = &image->sources[pick(image, image->count)];
        if (i % 4) {
            int r = i % 2 ? 8 : 24;
            int col = (x - image->left - RADIUS) / GRID + (int)pick(image, 2*r+1) - r;
            int row = (y - image->top - RADIUS) / GRID + (int)pick(image, 2*r+1) - r;
            if (col >= 0 && row >= 0 && col < image->columns && row < image->rows) {
                int near = image->grid[row * image->columns + col];
                if (near >= 0) src = &image->sources[near];
            }
        }
        float angle = i % 3 ? ((int)pick(image, 31) - 15) * 0.017453293f : 0;
        float scale = i % 3 ? 0.85f + 0.01f * pick(image, 31) : 1;
        float cs = cosf(angle)*scale, sn = sinf(angle)*scale;
        float mirror = pick(image, 2) ? 1 : -1;
        Sample s = {src, mirror*(cs*side.ux - sn*side.uy), cs*side.vx - sn*side.vy,
                         mirror*(sn*side.ux + cs*side.uy), sn*side.vx + cs*side.vy};
        Stats stats = {0};
        float error = 0;
        int n = 0;
        for (int j = 0; j < height; j += 6) for (int k = 0; k < width; k += 6) {
            float rgb[3];
            sample(image, s, k, j, rgb);
            add(&stats, rgb[0], rgb[1], rgb[2]);
            float neighbor[3];
            sample(image, s, k+2, j+2, neighbor);
            stats.detail += fabsf(neighbor[1] - rgb[1]);
            if (j >= OVERLAP && (!u || k >= OVERLAP)) continue;
            const uint8_t *old = at(image, side, u+k, v+j);
            for (int c = 0; c < 3; ++c) error += squared(rgb[c] - old[c]);
            ++n;
        }
        finish(&stats);
        float score = error / (3*n) + 2*squared(stats.deviation - guide.deviation)
                    + 12*squared(stats.detail - guide.detail);
        for (int c = 0; c < 3; ++c) score += squared(stats.mean[c] - guide.mean[c]) / 3;
        if (score >= lowest) continue;
        if (src->structure < 0) src->structure = structure(image, src->x, src->y);
        float distance = squared(src->x - x) + squared(src->y - y);
        score += (16 + squared(guide.deviation)) * (0.55f * src->uses + 6 * src->structure + fminf(2, distance / 140000));
        if (score < lowest) { lowest = score; best = s; }
    }
    return best;
}

// Separate soft lighting from fine texture. A smooth edge needs a continuous
// background even where the best available samples vary in brightness.
static void tone(Photo *image, Side side, int u, int v, float rgb[3]) {
    int radius = 12 + (v > 512 ? 512 : v);
    float weight = 0;
    for (int i = -12; i <= 12; ++i) {
        int a = u + i*radius/12;
        if (a < 0 || a >= side.length) continue;
        for (int j = 0; j < 6; ++j) {
            const uint8_t *p = guide_pixel(image, side, a, -1-j*(2+radius/32));
            float w = (13 - abs(i))*(6-j);
            for (int c = 0; c < 3; ++c) rgb[c] += w*p[c];
            weight += w;
        }
    }
    for (int c = 0; c < 3; ++c) rgb[c] /= weight;
}

static void extend(Photo *image, Side side) {
    for (int u = 0; u < side.length; u += STEP) {
        int width = side.length - u < SIDE ? side.length - u : SIDE;
        for (int v = -OVERLAP; v + OVERLAP < side.depth; v += STEP) {
            // Farther out, relax the guide toward the larger neighborhood.
            // A bright spot touching the edge shouldn't run across the canvas.
            int radius = (v + OVERLAP) / 2;
            if (radius > 192) radius = 192;
            Stats guide = {0};
            for (int i = -radius; i < width + radius; i += 3) {
                if (u+i < 0 || u+i >= side.length) continue;
                for (int j = 1; j <= 32 + radius/3; j += 3) {
                    const uint8_t *p = guide_pixel(image, side, u+i, -j);
                    add(&guide, p[0], p[1], p[2]);
                    guide.detail += abs(p[1] - guide_pixel(image, side, u+i, -j-3)[1]);
                }
            }
            finish(&guide);
            int height = side.depth - v < SIDE ? side.depth - v : SIDE;
            Sample s = choose(image, side, u, v, width, height, guide);
            // Adapt the broad tone separately, retaining the sampled detail.
            float field[5][5][3] = {0};
            for (int a = 0; a <= 4; ++a) for (int b = 0; b <= 4; ++b) {
                int pos = u + b*16, depth = v + a*16;
                tone(image, side, pos < side.length ? pos : side.length-1, depth > 0 ? depth : 0, field[a][b]);
            }
            float bias[3] = {0};
            int samples = 0;
            for (int j = 0; j < height; j += 4) for (int i = 0; i < width; i += 4) {
                float rgb[3];
                sample(image, s, i, j, rgb);
                for (int c = 0; c < 3; ++c) bias[c] += guide.mean[c] - rgb[c];
                ++samples;
            }
            for (int c = 0; c < 3; ++c) bias[c] *= 0.7f / samples;
            int col = (s.source->x - image->left - RADIUS) / GRID;
            int row = (s.source->y - image->top - RADIUS) / GRID;
            for (int a = row-2; a <= row+2; ++a) for (int b = col-2; b <= col+2; ++b) {
                if (a < 0 || a >= image->rows || b < 0 || b >= image->columns) continue;
                int index = image->grid[a*image->columns+b];
                if (index >= 0) image->sources[index].uses += 1.0f / (1 + abs(a-row) + abs(b-col));
            }
            float smooth = fminf(1, 6.0f/(guide.detail + 1));
            float amount = fminf(1, squared(guide.detail / 12));
            for (int j = v < 0 ? -v : 0; j < height; ++j) for (int i = 0; i < width; ++i) {
                uint8_t *p = at(image, side, u+i, v+j);
                float rgb[3];
                sample(image, s, i, j, rgb);
                float mix = u ? fminf(1, (i+1.0f)/(float)OVERLAP) : 1;
                if (v >= 0) mix = fminf(mix, (j+1.0f)/(float)OVERLAP);
                mix = mix*mix*(3 - 2*mix);
                float grain = 0;
                if (guide.detail < 10) {
                    float nearby[3];
                    sample(image, s, i+1, j, nearby);
                    grain = (rgb[1] - nearby[1]) * (1 - guide.detail/10);
                }
                for (int c = 0; c < 3; ++c) {
                    int a = j/16, b = i/16;
                    float fx = (i%16)/16.0f, fy = (j%16)/16.0f;
                    float top = (1-fx)*field[a][b][c] + fx*field[a][b+1][c];
                    float bottom = (1-fx)*field[a+1][b][c] + fx*field[a+1][b+1][c];
                    float light = (1-fy)*top + fy*bottom;
                    float value = rgb[c] + bias[c];
                    float detail = value - guide.mean[c];
                    value += smooth * (light + grain + amount * detail - value);
                    p[c] = (uint8_t)lrintf(fminf(255, fmaxf(0, p[c] + mix*(value - p[c]))));
                }
                p[3] = 255;
            }
        }
        if (u + width == side.length) break;
    }
}

// Carry the tone across the first join. Average the correction over a wider
// interval farther from the edge so a bright speck cannot turn into a streak.
static void blend_edge(Photo *image, Side side) {
    float delta[32][3];
    for (int u = 0; u < side.length; ++u) {
        const uint8_t *a = at(image, side, u, -1), *b = at(image, side, u, 0);
        for (int c = 0; c < 3; ++c) delta[u%32][c] = a[c] - b[c];
        for (int j = 0; j < 32 && j < side.depth; ++j) {
            uint8_t *p = at(image, side, u, j);
            int n = j < u ? j+1 : u+1;
            float amount = 0.75f * squared(1 - j/32.0f);
            for (int c = 0; c < 3; ++c) {
                float sum = 0;
                for (int k = 0; k < n; ++k) sum += delta[(u-k)%32][c];
                p[c] = (uint8_t)lrintf(fminf(255, fmaxf(0, p[c] + amount*sum/n)));
            }
        }
    }
}

int edge_fill(uint8_t *rgba, size_t stride, const uint8_t *mask, size_t maskStride,
              const uint8_t *excluded, int w, int h, uint32_t seed) {
    int l = w, r = 0, t = h, b = 0;
    size_t known = 0;
    for (int y = 0; y < h; ++y) for (int x = 0; x < w; ++x) {
        if (mask[y*maskStride+x]) continue;
        if (rgba[y*stride+(size_t)x*4+3] != 255) return 0;
        ++known;
        if (x < l) l = x;
        if (x >= r) r = x+1;
        if (y < t) t = y;
        if (y >= b) b = y+1;
    }
    if (r-l <= 2*RADIUS || b-t <= 2*RADIUS || (size_t)(r-l)*(b-t) != known) return 0;
    // If a manual exclusion cuts into the contact strip itself, use the
    // general masked search. It can match across gaps in the boundary.
    if (excluded) {
        for (int y = t; y < b; ++y) {
            const uint8_t *row = excluded + (size_t)y*w;
            if ((l && memchr(row+l, 255, OVERLAP)) || (r < w && memchr(row+r-OVERLAP, 255, OVERLAP))) return 0;
            if (((t && y < t+OVERLAP) || (b < h && y >= b-OVERLAP)) && memchr(row+l, 255, r-l)) return 0;
        }
    }
    int cols = (r-l-2*RADIUS-1)/GRID+1, rows = (b-t-2*RADIUS-1)/GRID+1;
    size_t capacity = (size_t)cols * rows;
    Source *sources = calloc(capacity, sizeof(Source));
    int *grid = malloc(capacity * sizeof(int));
    if (!sources || !grid) { free(sources); free(grid); return 0; }
    Photo image = {rgba, stride, l, t, excluded, w, sources, grid, 0, cols, rows, seed | 1};
    for (int j = 0; j < rows; ++j) for (int i = 0; i < cols; ++i) {
        int x = l+RADIUS+i*GRID, y = t+RADIUS+j*GRID;
        int allowed = 1;
        if (excluded) for (int k = y-RADIUS; k <= y+RADIUS; ++k) {
            if (memchr(excluded + (size_t)k*w + x-RADIUS, 255, 2*RADIUS+1)) { allowed = 0; break; }
        }
        grid[j*cols+i] = allowed ? image.count : -1;
        if (allowed) sources[image.count++] = (Source){x, y, 0, -1};
    }
    if (image.count >= 12) {
        Side sides[] = {
            {l-1, t, 0,1, -1,0, b-t, l}, {r, t, 0,1, 1,0, b-t, w-r},
            {0, t-1, 1,0, 0,-1, w, t}, {0, b, 1,0, 0,1, w, h-b}
        };
        for (int i = 0; i < 4; ++i) if (sides[i].depth) {
            extend(&image, sides[i]);
            blend_edge(&image, sides[i]);
        }
    }
    free(grid); free(sources);
    return image.count >= 12;
}
