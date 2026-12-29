#ifndef BrushPixels_h
#define BrushPixels_h
#include <stdint.h>
#include <stddef.h>
// Half-open bounds of nonzero alpha in premultiplied RGBA. Empty returns all zero.
void brush_alpha_bounds(const uint8_t *bytes, size_t width, size_t height, size_t stride, size_t bounds[4]);
void layer_extract_alpha(const uint8_t *rgba, size_t rgbaStride, uint8_t *gray, size_t grayStride, size_t width, size_t height);
void layer_unpremultiply_opaque(uint8_t *rgba, size_t stride, size_t width, size_t height);
void layer_restore_alpha(uint8_t *rgba, size_t stride, const uint8_t *alpha, size_t alphaStride, size_t width, size_t height);
// Pack straight luma and alpha from the unpainted composite. The map has width * height entries.
void brush_light_tones(const uint8_t *rgba, size_t stride, uint16_t *map, size_t width, size_t height);
// Premultiplied RGBA from 8.8 fixed-point tables. Both strides are in bytes.
void brush_light_paint(const uint8_t *coverage, size_t coverageStride, const uint16_t *map,
                       const uint16_t tones[256 * 4], const uint16_t transparent[256 * 4],
                       uint8_t *paint, size_t paintStride, size_t width, size_t height);
// The Pencil's paper grain under a tile whose top-left pixel is (originX, originY): 0 in its valleys, 255 on its peaks.
void pencil_tooth(uint8_t *tooth, int32_t width, int32_t height, int32_t originX, int32_t originY);
// Graphite laid (`coverage`, as 1 - e^-density) shown through the grain: the alpha the Pencil paints with.
void pencil_through_tooth(const uint8_t *coverage, size_t coverageStride, const uint8_t *tooth, uint8_t *out,
                          size_t outStride, int32_t width, int32_t height);
#include <stdbool.h>
typedef double MeshVertex __attribute__((ext_vector_type(4)));
void mesh_raster(const void *source, int sw, int sh, void *target, int w, int h, const MeshVertex *grid, int divisions,
                 int channels, bool deep, bool hdr, bool nearest);
#endif
