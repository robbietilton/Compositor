#ifndef CAMERA_RAW_HDR_GRADE_H
#define CAMERA_RAW_HDR_GRADE_H

#include <stddef.h>
#include <stdint.h>

#define CAMERA_RAW_HDR_CURVE 256
#define CAMERA_RAW_HDR_MIXER_FAMILIES 8
#define CAMERA_RAW_HDR_POINT_COLORS 8

/// Packed parameters for one native HDR Camera Raw grade (tone, color, effects and detail for M12.19D–E).
typedef struct {
    float exposure_stops;
    float contrast;
    float highlights;
    float shadows;
    float whites;
    float blacks;
    float saturation;
    float vibrance;
    float shadow_tint;
    float grade_balance;
    float grade_blending;
    int has_white_balance;
    float white_balance[9];
    int has_calibration;
    float calibration[9];
    int has_curve;
    float curve_tone[CAMERA_RAW_HDR_CURVE];
    float curve_red[CAMERA_RAW_HDR_CURVE];
    float curve_green[CAMERA_RAW_HDR_CURVE];
    float curve_blue[CAMERA_RAW_HDR_CURVE];
    float refine_saturation;
    int has_grading;
    float grade_shadow_hue;
    float grade_shadow_sat;
    float grade_shadow_lum;
    float grade_mid_hue;
    float grade_mid_sat;
    float grade_mid_lum;
    float grade_high_hue;
    float grade_high_sat;
    float grade_high_lum;
    float grade_global_hue;
    float grade_global_sat;
    float grade_global_lum;
    int has_mixer;
    float mixer_hue[CAMERA_RAW_HDR_MIXER_FAMILIES];
    float mixer_sat[CAMERA_RAW_HDR_MIXER_FAMILIES];
    float mixer_lum[CAMERA_RAW_HDR_MIXER_FAMILIES];
    int point_color_count;
    float point_color[CAMERA_RAW_HDR_POINT_COLORS * 9];
    int shadows_x_count;
    int shadows_k_count;
    float shadows_x_low;
    float shadows_x_step;
    float shadows_k_low;
    float shadows_k_step;
    const float *shadows_coefficients;
    int shadows_coeff_terms;
    float texture;
    float clarity;
    float dehaze;
    float glow;
    int glow_style;
    float glow_direction;
    float glow_spread;
    float glow_range;
    float glow_warmth;
    float glow_softness;
    float vignette_amount;
    float vignette_midpoint;
    float vignette_roundness;
    float vignette_feather;
    float vignette_highlights;
    int vignette_style;
    float grain_amount;
    float grain_size;
    float grain_roughness;
    uint32_t grain_seed;
    float grain_origin_x;
    float grain_origin_y;
    float grain_units_per_pixel;
    float sharpen_amount;
    float sharpen_radius;
    float noise_luminance;
    float noise_color;
    float render_scale;
} CameraRawHDRGradeParams;

/// One authoritative grade on premultiplied half-float extended sRGB in `rgba`.
void camera_raw_hdr_grade(uint16_t *rgba, size_t stride, size_t width, size_t height, const CameraRawHDRGradeParams *params);

#endif