# Photographic development architecture

Technical reference for contributors and release engineering. User-facing summaries live in [photographic-editing.md](photographic-editing.md). Package version rules live in [project-format.md](project-format.md).

## Authoritative imaging pathways

Camera Raw commits choose one route for the full authoritative render (`CameraRawGradePlan`):

| Route | When | Behavior |
|-------|------|----------|
| `native16` | SDR/UInt16 source, supported configuration | 16-bit native grade kernels |
| `nativeHDR` | HDR source, supported configuration | Half-float native HDR grade |
| `legacy8` | Unsupported preview overlay or incompatible stage | Entire grade on established 8-bit path |

A single unsupported control does not mix native and legacy stages in one commit.

**Three storage classes.** (1) Ordinary 8-bit layer PNG. (2) UInt16 PNG (`bitsPerComponent == 16`, non-HDR). (3) HDR deep layers (`DeepLayer.isHDR`, half-float extended sRGB, optional EXR package asset).

## HDR working representation

HDR pixels use premultiplied half-float **extended sRGB**. Highlights above 1.0 are meaningful in deep storage. The canvas may show tone-mapped or EDR views depending on display and document content.

## RAW source ownership

`RawSourceAsset` holds immutable bytes and metadata. `RawDevelopmentRenderer` (actor) materializes temp files for `CIRAWFilter`, assigns monotonic **revisions**, cancels older in-flight develops, and exposes `isLatestDevelopRevision` before `EditorSession.applyRawDevelopmentEdit` mutates the document.

## Persistent correction rendering

`LayerCorrectionStack` keeps an immutable **correction source** and ordered nodes. The display `imageFile` is regenerated from source + stack. GPU stage caches (`LayerCorrectionGPUContext`) are session-only.

## Correction-source EXR persistence

HDR stack sources serialize as OpenEXR in the package (format version 26). Validation runs before atomic package replacement. Saves below 26 reject EXR correction sources.

## Stage cache and history

Undo history and viewport are session-only. Correction stage caches are not written to disk.

## Preview generation and stale results

Preview jobs carry source revisions; stale preview results are discarded. RAW apply checks document id, layer id, source id, and develop revision before writing pixels.

## RAW development revision handling

`beginDevelop` increments `inFlightRevision` and cancels older tasks. `applyRawDevelopmentEdit` returns `false` if develop fails, revision is stale, or document/layer identity changed during the await.

## Transactional save

`ProjectController.write` calls `history.markSaved` only after `ProjectStore.save` succeeds. `ProjectSnapshotError` surfaces from `projectSnapshot()` when correction stack serialization fails; Save and Save As show an error and do not mark the document saved.

## Export and color proofing

`ImageExporter` respects HDR vs SDR targets; HDR raster export uses EXR where supported. Proofing paths target SDR RGB spaces.

## Numerical invariants

- Save rejects manifest/source mismatches (EXR at v&lt;26, malformed RAW filenames, oversize assets).
- `adjustsUnsupportedHDROptics` blocks chromatic removal, generic profile, defringe, vignette on HDR commits.
- Apple Super Resolution: `maxInputSide == 480`, 4× only, opaque 8-bit SDR.

## Reproduce validation

From the repository root (`Compositor.xcodeproj`):

### Ordinary regression

```sh
./scripts/regression.sh
```

Heavy plan (two excluded tests from default regression):

```sh
xcodebuild test -project Compositor.xcodeproj -scheme Compositor \
  -testPlan CompositorHeavy -destination 'platform=macOS'
```

### Ricoh RAW integration

```sh
export TEST_RUNNER_COMPOSITOR_RAW_FIXTURE_PATH="$(pwd)/work/camera-raw-parity/fixtures/Ricoh-GR-III.DNG"
xcodebuild test -project Compositor.xcodeproj -scheme Compositor -destination 'platform=macOS' \
  -only-testing:CompositorTests/RawDevelopmentIntegrationTests
```

Use the same variable name without `TEST_RUNNER_` when injecting into `.xctestrun` for hosted tests.

### Nikon photographic HDR acceptance

```sh
./scripts/download-hdr-photographic-fixtures.sh "$(pwd)/work/camera-raw-parity/fixtures/hdr-photographic"
export TEST_RUNNER_COMPOSITOR_HDR_PHOTOGRAPHIC_PRIMARY="$(pwd)/work/camera-raw-parity/fixtures/hdr-photographic/raw/IMAGE_021.NEF"
xcodebuild test -project Compositor.xcodeproj -scheme Compositor -destination 'platform=macOS' \
  -only-testing:CompositorTests/CameraRawPhotographicHDRAcceptanceTests
```

### HDR fixture acquisition

```sh
./scripts/download-hdr-photographic-fixtures.sh [output-dir]
```

Default output: `./work/camera-raw-parity/fixtures/hdr-photographic`.

### Matched Release performance benchmarks

```sh
./scripts/run-guided-filter-benchmark.sh
```

See [camera-raw-performance.md](camera-raw-performance.md) for scope sampling benchmarks.

### Diagnostic instrumentation

| Variable | Effect |
|----------|--------|
| `CAMERA_RAW_BENCHMARK=1` | Stage timing to stderr in app/tests |
| `TEST_RUNNER_CAMERA_RAW_BENCHMARK=1` | Hosted test benchmark mode |
| `CAMERA_RAW_TRACE_CHECKSUM=1` | Checksum lines in render trace |

Ordinary use leaves these unset.

## Local integration builds

Photographic work changes save format and pixel paths. When testing a local build against an installed upstream release, launch with `-SUEnableAutomaticChecks NO` so Sparkle does not replace the build before review.