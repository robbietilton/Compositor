#include "BrushPixels.h"
#include <math.h>

// Inverse map pixel centers within each triangle. Adjacent triangles share the same
// vertices and sample the original premultiplied pixels, even when the mesh folds.
static void triangle(const void *source, int sw, int sh, void *target, int w, int h,
                     MeshVertex a, MeshVertex b, MeshVertex c, int channels, bool deep, bool hdr, bool nearest) {
    int left = fmax(0, floor(fmin(a.x, fmin(b.x, c.x))));
    int right = fmin(w, ceil(fmax(a.x, fmax(b.x, c.x))));
    int top = fmax(0, floor(fmin(a.y, fmin(b.y, c.y))));
    int bottom = fmin(h, ceil(fmax(a.y, fmax(b.y, c.y))));
    b -= a;
    c -= a;
    double det = b.x * c.y - b.y * c.x;
    if (fabs(det) < 1e-10) return;
    for (int y = top; y < bottom; y++) {
        for (int x = left; x < right; x++) {
            double dx = x + 0.5 - a.x, dy = y + 0.5 - a.y;
            double u = (dx * c.y - dy * c.x) / det, v = (dy * b.x - dx * b.y) / det;
            if (u < -1e-9 || v < -1e-9 || u + v > 1.000000001) continue;
            double sx = a.z + u * b.z + v * c.z, sy = a.w + u * b.w + v * c.w;
            sx = fmin(sw - 1, fmax(0, nearest ? floor(sx) : sx - 0.5));
            sy = fmin(sh - 1, fmax(0, nearest ? floor(sy) : sy - 0.5));
            size_t i = ((size_t)sy * sw + (size_t)sx) * channels, out = ((size_t)y * w + x) * channels;
            size_t col = (int)sx + 1 < sw ? channels : 0, row = (int)sy + 1 < sh ? sw * channels : 0;
            float s = sx - (int)sx, t = sy - (int)sy;
            for (int k = 0; k < channels; k++, i++, out++) {
#define SAMPLE(type) (((const type *)source)[i] * (1-s) + ((const type *)source)[i+col] * s) * (1-t) \
                   + (((const type *)source)[i+row] * (1-s) + ((const type *)source)[i+row+col] * s) * t
                if (hdr) ((_Float16 *)target)[out] = SAMPLE(_Float16);
                else if (deep) ((uint16_t *)target)[out] = SAMPLE(uint16_t) + 0.5f;
                else ((uint8_t *)target)[out] = SAMPLE(uint8_t) + 0.5f;
#undef SAMPLE
            }
        }
    }
}

void mesh_raster(const void *source, int sw, int sh, void *target, int w, int h, const MeshVertex *grid, int divisions,
                 int channels, bool deep, bool hdr, bool nearest) {
    int stride = divisions + 1;
    for (int y = 0; y < divisions; y++) {
        for (int x = 0; x < divisions; x++) {
            const MeshVertex *p = grid + y * stride + x;
            triangle(source, sw, sh, target, w, h, p[0], p[1], p[stride+1], channels, deep, hdr, nearest);
            triangle(source, sw, sh, target, w, h, p[0], p[stride+1], p[stride], channels, deep, hdr, nearest);
        }
    }
}
