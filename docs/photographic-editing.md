# Photographic editing in Compositor

This page describes photographic workflows in Compositor: embedded RAW, persistent Camera Raw, high-precision stacks, and HDR. Capabilities differ by pixel representation; unsupported combinations are refused rather than silently degraded.

## RAW development

**Supported import.** Camera RAW files import through the standard import path. Supported decoding is provided by the system RAW pipeline (`CIRAWFilter`), with an optional **Apple RAW 9** decoder when the runtime reports that version after assignment.

**Embedded original.** Projects that retain a RAW layer store the original camera bytes in the package at `images/<source-id>.raw-source.<ext>` (format version 25+). The photograph stays editable after the external file is moved or deleted.

**R redevelopment.** Open **Edit RAW Development** on a RAW-backed layer. Changes live in a draft until **Apply**; **Cancel** discards the draft. **Apply** re-reads the embedded bytes at 16-bit (or HDR when extended dynamic range is enabled), commits one undo step, and updates the developed layer. **Bake** makes the current pixels authoritative and removes editable RAW ownership.

**Decoder version.** The effective decoder version reported by the system is stored per project. Unsupported decoder requests are refused rather than silently ignored.

**Destructive vs persistent Camera Raw.** The **Camera Raw filter** on an ordinary layer is destructive for that edit session. A **correction stack** with a `cameraRawFull` node is non-destructive: the immutable source and stack JSON are saved in the package. Geometry-only stacks persist partial Camera Raw (format 23); full stacks require format 24+.

**Save and reopen.** RAW settings, metadata, as-shot values, and source bytes round-trip in the project. Uncommitted RAW drafts are not saved.

## Camera Raw panel

The filter and stack editor expose sections in this order:

1. **Light** — exposure, contrast, highlights, shadows, whites, blacks, texture, clarity, dehaze; **Auto** tone from a luminance histogram.
2. **Color** — white balance (relative on rendered layers; absolute sensor values on RAW sources), profile.
3. **Color Grading** — three-way wheels.
4. **Effects** — post-crop vignette, grain, glow styles (including motion and streak variants).
5. **Curve** — parametric and point curves.
6. **Color Mixer** — hue/saturation/luminance by color range.
7. **Detail** — sharpening, noise reduction; on RAW sources, **Raw Details** and sensor-stage color noise reduction.
8. **Optics** — lens corrections, defringe, **Lens Blur** (aperture-shaped blur; optional depth-based focus when DepthMini is available), **Lens Profile** (Apple native, optional Lensfun match from user-imported XML, or off).
9. **Geometry** — upright, guides, perspective tools, horizon, crop, miniature, reshape integration.
10. **Calibration** — camera color calibration.

**Masks** sit below the ten sections: selection, object, color range, layer mask, gradients, brush-painted regions, and per-mask adjustments.

**Presets** store named, additive snapshots of selected groups; apply merges into the current settings.

**Lens Blur** uses Metal bokeh when available; otherwise a Gaussian fallback is reported in the UI.

**Previews.** Interactive previews use reduced resolution and progressive updates while sliders move. Committing the filter or stack re-renders at full resolution. Measured timings are workload-specific; this document does not state end-to-end latency guarantees.

## High-precision editing

| Mode | Meaning |
|------|---------|
| Ordinary 8-bit SDR | Standard layer PNG; display and most filters use 8-bit sRGB paths. |
| Native UInt16 SDR | 16-bit PNG layers; editing preserves 16-bit where the pipeline allows. |
| Floating-point HDR | Half-float extended sRGB; values above display white are retained in deep storage. |

**Correction stacks** evaluate an immutable source through ordered nodes (geometry, reshape, full Camera Raw). Stage caches exist only for the current session.

**Limitations.** Some overlays (sharpen mask, lens blur depth preview, local mask visualization) force an 8-bit preview route. Mixed precision in one stack follows the strictest compatible route (`CameraRawGradePlan`).

## HDR photography

**Extended-range RAW.** When **extended dynamic range** is enabled in RAW development, the developed layer may become an HDR asset.

**EDR displays.** On compatible displays, the canvas can present extended range when the document contains HDR layers.

**HDR correction stacks** may persist the stack source as OpenEXR (format version 26).

**Export.** HDR content can export to OpenEXR from supported export paths. Tone-mapped SDR output is available where the exporter clamps or maps highlights for 8-bit/16-bit targets.

**HDR optical adjustments.** Manual distortion and calibrated Lensfun (when selected) can run on HDR grades. **Unsupported on HDR** (the grade refuses or uses a documented fallback): remove chromatic aberration, generic lens profile, purple/green defringe, and post-crop vignette in Optics.

Not every RAW file contains useful highlight headroom; extended range depends on the scene and development choices.

## Color management

**sRGB** is the default working space for projects and ordinary export.

**Display P3** export is available where the export UI offers a P3 destination.

**Output formats** include 8-bit and 16-bit PNG and JPEG where the pixel representation allows.

**RGB proofing** simulates an output RGB space on the canvas. Current proofing targets SDR viewing; HDR layers may be tone-mapped for proof display.

Display P3 export does not by itself imply full wide-gamut editing through every tool.

## Apple Super Resolution (Image Size)

When the system Vision model is available:

- **4×** enlargement only (quarter-resolution analysis pass at **up to 480 px** per side; output up to 1920 px on the long edge from a 480 px input).
- **Opaque 8-bit SDR** layers only.
- **Not supported** on HDR, UInt16 deep layers, or correction-stack sources that require deep storage.

Availability is checked at runtime; the control is disabled when unsupported. This path is not presented as a replacement for Lanczos resampling in general.