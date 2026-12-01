# Third-party notices

This document summarizes licenses and redistribution posture for components relevant to release engineering. It is not legal advice. Items marked **unresolved** need separate review before public distribution.

## Compositor application sources

| Component | Source | License | In production app |
|-----------|--------|---------|-------------------|
| Compositor (Swift, C, Metal) | This repository | [MIT](LICENSE) (Wonder Assembly LLC, 2026) | Yes |

## Swift Package Manager dependencies

| Component | Version | Source | License | In production app |
|-----------|---------|--------|---------|-------------------|
| Sparkle | 2.10.0 (`eef1a539…`) | https://github.com/sparkle-project/Sparkle | MIT (see SPDX text in package checkout `LICENSE`) | Yes (embedded framework) |

Resolved in `Compositor.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.

## Runtime downloads (not in the app bundle)

| Component | Source | License | Attribution | In production app |
|-----------|--------|---------|-------------|-------------------|
| DepthMini (Core ML) | GitHub release `depth-model-1/` (pinned SHA256 in `DepthModel.swift`) | Parent [Depth Anything V2 Small](https://github.com/DepthAnything/Depth-Anything-V2) Apache-2.0; MobileNetV3 weights BSD-3-Clause | README § License; first-use download in Volumetric Light / Lens Blur depth path | Downloaded to Application Support on first use |
| Lensfun calibration database | User-imported XML only | Database **CC BY-SA 3.0** (Lensfun project); Lensfun **library** LGPL-3.0 (not used) | In-app Lens Profile panel | No — user selects files; stored under `~/Library/Application Support/Compositor/Lensfun Database/` |

Compositor does **not** ship or execute Lensfun library code. Optical corrections use first-party kernels in `LensPixels.c` driven by parsed calibration data.

## Bundled non-code resources

| Resource | Provenance | License | In production app |
|----------|------------|---------|-------------------|
| `CameraRawTables.bin`, `CameraRawShadows.bin` | Generated lookup tables for Camera Raw | Part of MIT app sources | Yes |
| `Assets.xcassets` (app icon) | First-party | MIT app sources | Yes |
| DMG backgrounds `scripts/dmg/dmg-bg*.jpg` | First-party art for release DMG | MIT app sources | No (installer only) |

## Build and release tooling (not in app)

| Tool | Use | License |
|------|-----|---------|
| [create-dmg](https://github.com/create-dmg/create-dmg) | Optional DMG layout (`scripts/release.sh`) | MIT |

## Test and research fixtures (not shipped)

| Asset | Provenance | License / status | Bundled |
|-------|------------|------------------|---------|
| Nikon HDR primary `IMAGE_021.NEF` | [hdr-sample-images](https://github.com/aaron-rust/hdr-sample-images) | **CC0 1.0**; SHA256 pinned in `scripts/download-hdr-photographic-fixtures.sh` | No — opt-in tests / local `work/` |
| Ricoh `Ricoh-GR-III.DNG` | Local integration fixture | **Unresolved redistribution** — not committed; developer-supplied path only | No |
| Geometry validation photographs | Local `work/geometry-validation/originals` | **Unresolved** — gitignored | No |

## Research provenance (no copied GPL implementation)

Repository search found **no** Greycard, libraw, RawSpeed, or similar GPL implementation sources. RAW development uses Apple `CIRAWFilter` / first-party `RawImporter`. Public mathematical methods (e.g. lens distortion models) are implemented independently; this is engineering posture, not a legal clearance.

## Apple system frameworks

Compositor uses Apple frameworks (AppKit, SwiftUI, Core Image, Metal, Vision, Core ML where applicable). System APIs are subject to Apple's SDK and platform terms.

## Unresolved before distribution

1. **Privacy manifest** — No `PrivacyInfo.xcprivacy` in the repository; Apple may require required-reason API declarations for a notarized build targeting current SDKs. **Requires review.**
2. **Ricoh DNG** — Used only when a developer sets `COMPOSITOR_RAW_FIXTURE_PATH`; provenance for redistribution is **unresolved**.
3. **DepthMini** — Attribution and license text should appear in user-visible notices if the model is distributed to end users (currently downloaded on demand; see README).

For Sparkle update signing, EdDSA keys and `sign_update` live outside the repository (`scripts/publish.sh`).