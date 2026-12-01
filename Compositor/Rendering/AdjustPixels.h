#ifndef AdjustPixels_h
#define AdjustPixels_h
#include <stdint.h>
#include <stddef.h>
// Gradient Map on premultiplied RGBA pixels (4 bytes per pixel, `stride` bytes per row): each pixel's
// luminance picks a color from `table` (256 × 3 straight sRGB bytes, darkest first). Alpha is kept and
// fully transparent pixels are left alone.
void adjust_gradient_map(uint8_t *rgba, size_t width, size_t height, size_t stride, const uint8_t *table);
// Film grain on premultiplied RGBA pixels: the same brightness change on all three channels, strongest
// in the midtones. `amount` is 0–100, `size` the grain's scale in document units, and `roughness`
// (0–100) adds smaller irregular particles whose scale remains relative to `size`. Pixel (x, y) sits at (originX + (x + 0.5) × unitsPerPixel,
// originY + (y + 0.5) × unitsPerPixel), and its grain depends only on that position and `seed`, so a
// piece of an image gets the same grain as that part of the whole.
void adjust_grain(uint8_t *rgba, size_t width, size_t height, size_t stride, double amount, double size,
                  double roughness, uint32_t seed, double originX, double originY, double unitsPerPixel);
// Black & White on premultiplied RGBA pixels, the way Photoshop's is: a color is split into the gray
// it contains, the secondary (cyan/magenta/yellow) between its two brightest channels, and the primary
// (red/green/blue) of its brightest, and each of those six ranges has its own weight. `weights` is six
// floats in the order red, yellow, green, cyan, blue, magenta, as fractions (Photoshop's 40% is 0.4).
// Pure red at the default 40% comes out 40% gray, as it does there. With `tint`, the result is colored
// at `tintHue` degrees and `tintSaturation` (0–1) while keeping that gray as its lightness.
void adjust_black_white(uint8_t *rgba, size_t width, size_t height, size_t stride, const float *weights,
                        int tint, double tintHue, double tintSaturation);
// Color Balance on premultiplied RGBA pixels. `shadows`, `midtones` and `highlights` are each three
// floats — cyan/red, magenta/green, yellow/blue — from -1 to 1 (Photoshop's -100 to 100). Each pixel is
// shifted by however much it belongs to each tonal range, and with `preserveLuminosity` its original
// brightness is put back afterwards, so only the color moves.
void adjust_color_balance(uint8_t *rgba, size_t width, size_t height, size_t stride, const float *shadows,
                          const float *midtones, const float *highlights, int preserveLuminosity);
// After resampling with a filter that rings (Lanczos), premultiplied RGBA colors can exceed their alpha;
// this clamps each channel back to its pixel's alpha. `count` is the number of pixels.
void rgba_clamp_premultiplied(uint8_t *rgba, size_t count);
// One step of Camera Raw: up to eight measured color tables (`size`³ sRGB colors, red slowest, 3 bytes each) blended
// by weight, for settings between the ones measured. A null table is no change.
typedef struct {
    const uint8_t *table[8];
    float weight[8];
} CameraRawStage;
// Runs `count` stages in order over a `grid`³ lattice of sRGB colors into `out` (3 floats per color, 0…1, red
// slowest), so a whole run of stages costs a pixel one lookup.
void camera_raw_compose(float *out, int grid, const CameraRawStage *stages, int count, int size);
// Runs `count` stages over every entry of a composed table already made (3 floats a color), in place.
void camera_raw_compose_onto(float *table, int grid, const CameraRawStage *stages, int count, int size);
// Runs a composed table's colors through a tone curve, then each channel's curve (256 entries each), in place.
// `refineSaturation` is −1…1. Zero leaves the curves as they are. Below zero blends toward a luminance-only
// curve; above zero scales chroma about Rec. 709. Same formula as the 8-bit curve pass.
void camera_raw_table_curves(float *table, int grid, const float *toneLut, const float *redLut, const float *greenLut,
                             const float *blueLut, double refineSaturation);
// How many times the native 16-bit stages have run since the last reset. A route log does not prove a kernel ran.
typedef struct {
    int detail;
    int sharpen;
    int noiseLuminance;
    int noiseColor;
    int pointColor;
    int textureClarity;
    int dehaze;
    int glow;
    int vignette;
    int grain;
    int lensBlur;
    int calibration;
    int shadows;
    int lookup;
} CameraRawNativeStageCounts;
void camera_raw_native_stage_lens_blur(void);
void camera_raw_native_stages_reset(void);
void camera_raw_native_stages_read(CameraRawNativeStageCounts *out);
// The render on this thread records into `trace` as well as the process-global counters.
// Pass NULL to record only the global counters. The kernels add their counts on the calling
// thread, after their own parallel work, so two renders on different threads do not share a trace.
void camera_raw_native_trace_begin(CameraRawNativeStageCounts *trace);
void camera_raw_native_trace_end(void);
// Camera Raw's histogram (256 bins each of red, green and blue, added into `bins`) and vectorscope (`side`² cells,
// added into `scope`) from every `step`th pixel each way, opaque ones counting by their alpha.
void camera_raw_scope(const uint8_t *rgba, size_t width, size_t height, size_t stride, int step, double *bins, double *scope,
                      int side);
// One stage on one sRGB color (0…1), in place.
void camera_raw_stage_color(const CameraRawStage *stage, int size, double *rgb);
// What Camera Raw's adaptive sliders read from an image, as sRGB levels (0…1), opaque pixels counting by their
// alpha: the mean of each pixel's brightest channel in linear light (Contrast), the mean linear luminance (Shadows),
// and the log-average of the brightest channel (Highlights).
void camera_raw_statistics(const uint8_t *rgba, size_t width, size_t height, size_t stride, double *out);
// Same statistics on premultiplied 16-bit sRGB. Encoded levels still land in `out` as 0…1.
void camera_raw_statistics16(const uint16_t *rgba, size_t width, size_t height, size_t stride, double *out);
// Camera Raw's Light and Color groups on premultiplied RGBA pixels, through one composed table (null for none).
// `clipping` 0 renders the grade; 1 replaces it with a highlight-clip view (clipped channels lit on black); 2 replaces
// it with a shadow-clip view (clipped channels dark on white). Alpha is kept.
void adjust_camera_raw(uint8_t *rgba, size_t width, size_t height, size_t stride, const float *table, int grid,
                       int clipping);
// Same table semantics on premultiplied 16-bit sRGB (`uint16_t` RGBA, alpha last, little-endian rows).
void adjust_camera_raw16(uint16_t *rgba, size_t width, size_t height, size_t stride, const float *table, int grid,
                         int clipping);
// The Metal lookup's supported table domain. The original CPU path handles other tables.
int camera_raw_lookup_is_valid(const float *table, int grid);
// Resolve GPU pixels near a rounding boundary with the original double-precision composed lookup.
void camera_raw_repair_lookup(uint8_t *result, const uint8_t *source, const uint8_t *uncertain,
                               size_t width, size_t height, size_t stride, const float *table, int grid);
// Camera Raw Effects after Light and Color. Texture is a fine local contrast, Clarity a broader one.
// Dehaze raises contrast and saturation when positive and lifts the shadows when negative. Glow, its
// range, spread and warmth do nothing until `glow` is above zero: styles are 0 diffusion, 1 bloom,
// 2 halation, 3 motion (one way along `glowDirection`) and 4 streak (both ways). Direction is degrees
// counterclockwise from +x, 0 right and 90 up, matching Motion Blur's angle; softness 0…100 fades the
// trail's far end, and both only affect Motion and Streak. Vignette styles are 0 highlight priority,
// 1 color priority, 2 paint overlay; Highlights protects bright pixels only while the amount darkens.
// `scale` is preview pixels per layer pixel, so the radii match a full-size render. Grain is applied
// separately. Alpha is kept.
// Blue over clipped shadows and red over clipped highlights, on top of the grade. Preview only.
// Camera Raw's Shadows, adapting to the picture region by region as Photoshop's does. `coefficients` are three planes
// (lift, gain above, gain below) of `kCount` rows by `xCount` columns; see AdjustPixels.c.
void adjust_camera_raw_shadows(uint8_t *rgba, size_t width, size_t height, size_t stride, const float *coefficients,
                               int xCount, float xLow, float xStep, int kCount, float kLow, float kStep);
void adjust_camera_raw_shadows16(uint16_t *rgba, size_t width, size_t height, size_t stride, const float *coefficients,
                                 int xCount, float xLow, float xStep, int kCount, float kLow, float kStep);
void adjust_camera_raw_clip_overlay(uint8_t *rgba, size_t width, size_t height, size_t stride, int shadows, int highlights);
// Curve, Color Mixer, and Color Grading after the basic grade. `toneLut` and the channel LUTs are 256
// entries. `mixer` is 24 floats: hue, saturation, luminance for eight families, −1…1. Each point color is
// 9 floats (hue, saturation, luminance, three shifts −1…1, three range half-widths). `grade` is four wheels
// of hue turns, saturation 0…1, and luminance −1…1. `visualize` darkens pixels outside that point color.
// `mixerTable` and `gradeTable` (null for none) are the Color Mixer's and Color Grading's composed tables, `grid`³
// colors, run after the curve and before the grading formula.
void adjust_camera_raw_curve_color(uint8_t *rgba, size_t width, size_t height, size_t stride,
                                   const float *toneLut, const float *redLut, const float *greenLut, const float *blueLut,
                                   double refineSaturation, const float *mixer, int pointCount, const float *points,
                                   const float *grade, double blending, double balance, int visualize,
                                   const float *mixerTable, const float *gradeTable, int grid);
void adjust_camera_raw_effects(uint8_t *rgba, size_t width, size_t height, size_t stride,
                               double texture, double clarity, double dehaze,
                               double glow, int glowStyle, double glowRange, double glowSpread, double glowWarmth,
                               double glowDirection, double glowSoftness,
                               double vignetteAmount, double vignetteMidpoint, double vignetteRoundness,
                               double vignetteFeather, double vignetteHighlights, int vignetteStyle,
                               double scale);
// Standalone Vignette: blends straight sRGB toward the selected edge color using Camera Raw's
// falloff shape and Highlight Priority. Preserves the source alpha and premultiplied storage.
// The vignette is shaped to the frame (in the image's pixels). With fillsClear it paints transparent pixels too;
// without, it recolors only the pixels that are there.
void adjust_colored_vignette(uint8_t *rgba, size_t width, size_t height, size_t stride,
                             double frameX, double frameY, double frameWidth, double frameHeight, int fillsClear,
                             double amount, double midpoint, double roundness, double feather,
                             double highlights, double red, double green, double blue);
// Local luminance contrast with independent shadow, midtone, and highlight gains.
// `blurred` is the same premultiplied RGBA image blurred at the chosen detail radius.
void adjust_tonal_contrast(uint8_t *rgba, const uint8_t *blurred, size_t width, size_t height,
                           size_t stride, size_t blurredStride, double amount,
                           double shadows, double midtones, double highlights);
// Set by the app to run Luminance noise reduction's non-local means on the GPU (MetalNonlocalMeans): `luma` and
// `coverage` in, `out` the smoothed brightness, all width × height. Returns 0 to have it worked out here instead.
extern int (*adjust_nonlocal_means_gpu)(const float *luma, const float *coverage, float *out, size_t width, size_t height,
                                        int search, int patch, double h, double sigma);
/// CPU non-local means on a linear luminance plane (GPU when installed, otherwise the banded CPU path).
int adjust_nonlocal_means_luma(const float *luma, const float *coverage, float *out, size_t width, size_t height,
                               int search, int patch, double h, double sigma);
// Manual noise reduction, then sharpening. `scale` maps radius to preview pixels. Applied after the creative grade.
void adjust_camera_raw_detail(uint8_t *rgba, size_t width, size_t height, size_t stride,
                              double sharpenAmount, double sharpenRadius, double sharpenDetail, double sharpenMasking,
                              double noiseLuminance, double noiseLuminanceDetail, double noiseLuminanceContrast,
                              double noiseColor, double noiseColorDetail, double noiseColorSmoothness, double scale);
// The same Detail kernel on premultiplied 16-bit sRGB. Encoded channels are `channel / alpha`, then Rec.709 luma.
// Luminance noise reduction, color noise reduction, then sharpening. `scale` is preview pixels per layer pixel.
void adjust_camera_raw_detail16(uint16_t *rgba, size_t width, size_t height, size_t stride,
                                double sharpenAmount, double sharpenRadius, double sharpenDetail, double sharpenMasking,
                                double noiseLuminance, double noiseLuminanceDetail, double noiseLuminanceContrast,
                                double noiseColor, double noiseColorDetail, double noiseColorSmoothness, double scale);
// Point Color on premultiplied 16-bit sRGB, after the mixer table and before Color Grading. Each point is 9 floats,
// the same layout as the 8-bit kernel. Hue wrap, range falloff, and near-neutral rejection stay as they are there.
void adjust_camera_raw_point_color16(uint16_t *rgba, size_t width, size_t height, size_t stride,
                                     const float *points, int pointCount);
// Texture and Clarity on premultiplied 16-bit sRGB. Fine and coarse guided filters of encoded Rec. 709 luma,
// radii in proportion to the long side, then the same luminance scale as the 8-bit effects pass. Dehaze, glow,
// and vignette are not part of this pass.
void adjust_camera_raw_texture_clarity16(uint16_t *rgba, size_t width, size_t height, size_t stride,
                                         double texture, double clarity);
// Dehaze on premultiplied 16-bit sRGB, after Texture and Clarity. `amount` is −100…100.
// The haze color is the alpha-weighted mean of the brightest one percent by encoded Rec. 709 luminance,
// in 65,536 bins. Pixels that round to the same bin are ties and are included or excluded together.
// Positive removes that color by the existing transmission formula; negative veils with it.
void adjust_camera_raw_dehaze16(uint16_t *rgba, size_t width, size_t height, size_t stride, double amount);
// Glow on premultiplied 16-bit sRGB after Dehaze. Same highlight-threshold and blur model as the 8-bit effects pass.
void adjust_camera_raw_glow16(uint16_t *rgba, size_t width, size_t height, size_t stride,
                              double glow, int glowStyle, double glowRange, double glowSpread, double glowWarmth,
                              double glowDirection, double glowSoftness, double scale);
// Post-crop vignette on premultiplied 16-bit sRGB. Uses `effects_vignette` with the existing style semantics.
void adjust_camera_raw_vignette16(uint16_t *rgba, size_t width, size_t height, size_t stride,
                                    double vignetteAmount, double vignetteMidpoint, double vignetteRoundness,
                                    double vignetteFeather, double vignetteHighlights, int vignetteStyle);
// Film grain on premultiplied 16-bit sRGB. Same seeded lattice as `adjust_grain`, document-space sampling via
// `originX`, `originY`, and `unitsPerPixel` (preview pixels per layer pixel).
void adjust_camera_raw_grain16(uint16_t *rgba, size_t width, size_t height, size_t stride,
                               double amount, double size, double roughness, uint32_t seed,
                               double originX, double originY, double unitsPerPixel);
// Preview only: white where sharpening would land, black where masking protects. Uses the current sharpen sliders.
void adjust_camera_raw_sharpen_mask_overlay(uint8_t *rgba, size_t width, size_t height, size_t stride,
                                            double sharpenRadius, double sharpenDetail, double sharpenMasking, double scale);
// Chromatic aberration, lens distortion, defringe, and lens-vignetting correction. `distortionK` matches `lens_distort`.
void adjust_camera_raw_optics(uint8_t *rgba, size_t width, size_t height, size_t stride,
                              int removeChromatic, int lensProfile, double profileDistortion, double profileVignetting,
                              double distortionK, double purpleAmount, double purpleHueLow, double purpleHueHigh,
                              double greenAmount, double greenHueLow, double greenHueHigh,
                              double vignetteAmount, double vignetteMidpoint, double scale,
                              const uint8_t *exposureTables, int tableSize);
void adjust_camera_raw_optics16(uint16_t *rgba, size_t width, size_t height, size_t stride,
                                int removeChromatic, int lensProfile, double profileDistortion, double profileVignetting,
                                double distortionK, double purpleAmount, double purpleHueLow, double purpleHueHigh,
                                double greenAmount, double greenHueLow, double greenHueHigh,
                                double vignetteAmount, double vignetteMidpoint, double scale,
                                const uint8_t *exposureTables, int tableSize);
// Camera calibration before the main grade. Primary hue and saturation shifts are −100…100; shadow tint is green/magenta.
void adjust_camera_raw_calibration(uint8_t *rgba, size_t width, size_t height, size_t stride,
                                   double shadowTint, double redHue, double redSaturation,
                                   double greenHue, double greenSaturation, double blueHue, double blueSaturation,
                                   int processVersion);
void adjust_camera_raw_calibration16(uint16_t *rgba, size_t width, size_t height, size_t stride,
                                     double shadowTint, double redHue, double redSaturation,
                                     double greenHue, double greenSaturation, double blueHue, double blueSaturation,
                                     int processVersion);
#endif
