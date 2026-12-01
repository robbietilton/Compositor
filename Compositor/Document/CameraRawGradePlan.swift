import CoreGraphics

/// Decides whether a Camera Raw configuration can stay on the native 16-bit grade, or must use the
/// established 8-bit path for the whole authoritative render. A single unsupported stage does not
/// mix with native stages.
nonisolated struct CameraRawGradePlan: Equatable, Sendable {
    enum Route: String, Sendable {
        case native16
        case legacy8
        case nativeHDR
    }

    let route: Route
    /// Nil when `route` is native. Otherwise the first reason the configuration cannot stay native.
    let legacyReason: String?

    /// The first HDR-incompatible control in `settings`, or nil when the configured grade is supported on HDR.
    static func unsupportedHDRReason(_ settings: CameraRawSettings) -> String? {
        let settings = settings.normalized
        if settings.optics.adjustsUnsupportedHDROptics { return "optics" }
        return nil
    }

    static func make(settings: CameraRawSettings, hasSelection: Bool = false, lensfunSelected: Bool = false,
                     sharpenMask: Bool = false, visualizesLensBlurDepth: Bool = false,
                     visualizesLocalMask: Bool = false, sourceIsHDR: Bool = false) -> Self {
        let settings = settings.normalized
        if sourceIsHDR {
            if sharpenMask { return Self(route: .legacy8, legacyReason: "sharpen mask") }
            if visualizesLensBlurDepth { return Self(route: .legacy8, legacyReason: "lens blur depth visualization") }
            if visualizesLocalMask { return Self(route: .legacy8, legacyReason: "local mask visualization") }
            if let reason = unsupportedHDRReason(settings) { return Self(route: .nativeHDR, legacyReason: reason) }
            return Self(route: .nativeHDR, legacyReason: nil)
        }
        _ = hasSelection
        if sharpenMask { return Self(route: .legacy8, legacyReason: "sharpen mask") }
        if visualizesLensBlurDepth { return Self(route: .legacy8, legacyReason: "lens blur depth visualization") }
        if visualizesLocalMask { return Self(route: .legacy8, legacyReason: "local mask visualization") }
        // Sharpening, luminance noise reduction, and color noise reduction run after the native grade.
        // The sharpen-mask overlay is a preview paint: callers that ask for it stay on the 8-bit path,
        // and commit does not ask, so the overlay does not change the committed route.
        _ = lensfunSelected
        return Self(route: .native16, legacyReason: nil)
    }
}
