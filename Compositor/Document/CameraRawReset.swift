import Foundation

/// The Camera Raw panel's sections, each of which can be put back to its defaults on its own.
nonisolated enum CameraRawGroup: String, CaseIterable, Sendable {
    case light = "Light"
    case color = "Color"
    case effects = "Effects"
    case curve = "Curve"
    case mixer = "Color Mixer"
    case grading = "Color Grading"
    case detail = "Detail"
    case optics = "Optics"
    case geometry = "Geometry"
    case calibration = "Calibration"

    /// The panel's fixed top-to-bottom section order. Declared with the model, not buried in a view, so a test can
    /// assert section order without driving the interface.
    static let panelOrder: [CameraRawGroup] = [.light, .color, .grading, .effects, .curve, .mixer, .detail,
                                               .optics, .geometry, .calibration]
}

nonisolated extension CameraRawSettings {
    /// These settings with `group` back to its defaults, choices and midpoints included; the other sections unchanged.
    func resetting(_ group: CameraRawGroup) -> Self {
        var result = self
        if group == .geometry {
            let focal = result.geometry.focalLengthMm
            let sensor = result.geometry.sensorWidthMm
            Self.copy(group, from: CameraRawSettings(), to: &result)
            result.geometry.focalLengthMm = focal
            result.geometry.sensorWidthMm = sensor
        } else {
            Self.copy(group, from: CameraRawSettings(), to: &result)
        }
        return result
    }

    /// New settings carrying only `group` from these.
    func keeping(_ group: CameraRawGroup) -> Self {
        var result = CameraRawSettings()
        Self.copy(group, from: self, to: &result)
        return result
    }

    /// Whether `group` is as new settings have it, so there is nothing to reset.
    /// Geometry ignores EXIF focal / sensor, which Reset Geometry keeps for Volume Auto.
    func isDefault(_ group: CameraRawGroup) -> Bool {
        if group == .geometry {
            var kept = keeping(.geometry)
            kept.geometry.focalLengthMm = 0
            kept.geometry.sensorWidthMm = 0
            return kept == CameraRawSettings()
        }
        return keeping(group) == CameraRawSettings()
    }

    static func copy(_ group: CameraRawGroup, from source: Self, to target: inout Self) {
        switch group {
        case .light:
            target.exposure = source.exposure
            target.contrast = source.contrast
            target.highlights = source.highlights
            target.shadows = source.shadows
            target.whites = source.whites
            target.blacks = source.blacks
        case .color:
            target.whiteBalance = source.whiteBalance
            target.temperature = source.temperature
            target.tint = source.tint
            target.vibrance = source.vibrance
            target.saturation = source.saturation
        case .effects:
            target.texture = source.texture
            target.clarity = source.clarity
            target.dehaze = source.dehaze
            target.glow = source.glow
            target.glowStyle = source.glowStyle
            target.glowRange = source.glowRange
            target.glowSpread = source.glowSpread
            target.glowWarmth = source.glowWarmth
            target.glowDirection = source.glowDirection
            target.glowSoftness = source.glowSoftness
            target.vignetteAmount = source.vignetteAmount
            target.vignetteStyle = source.vignetteStyle
            target.vignetteMidpoint = source.vignetteMidpoint
            target.vignetteRoundness = source.vignetteRoundness
            target.vignetteFeather = source.vignetteFeather
            target.vignetteHighlights = source.vignetteHighlights
            target.grainAmount = source.grainAmount
            target.grainSize = source.grainSize
            target.grainRoughness = source.grainRoughness
        case .curve: target.curve = source.curve
        case .mixer: target.mixer = source.mixer
        case .grading: target.grading = source.grading
        case .detail: target.detail = source.detail
        case .optics: target.optics = source.optics
        case .geometry:
            target.geometry = source.geometry
            target.horizon = source.horizon
            target.perspectiveTools = source.perspectiveTools
            target.miniature = source.miniature
            target.crop = source.crop
            target.automaticHorizonAngle = source.automaticHorizonAngle
        case .calibration: target.calibration = source.calibration
        }
    }
}

extension FilterEdit {
    /// Whether the panel's eye for `group` is open.
    func shows(_ group: CameraRawGroup) -> Bool {
        switch group {
        case .light: return showsCameraRawLight
        case .color: return showsCameraRawColor
        case .effects: return showsCameraRawEffects
        case .curve: return showsCameraRawCurve
        case .mixer: return showsCameraRawMixer
        case .grading: return showsCameraRawGrading
        case .detail: return showsCameraRawDetail
        case .optics: return showsCameraRawOptics
        case .geometry: return showsCameraRawGeometry
        case .calibration: return showsCameraRawCalibration
        }
    }

    func setShows(_ group: CameraRawGroup, _ shown: Bool) {
        switch group {
        case .light: showsCameraRawLight = shown
        case .color: showsCameraRawColor = shown
        case .effects: showsCameraRawEffects = shown
        case .curve: showsCameraRawCurve = shown
        case .mixer: showsCameraRawMixer = shown
        case .grading: showsCameraRawGrading = shown
        case .detail: showsCameraRawDetail = shown
        case .optics: showsCameraRawOptics = shown
        case .geometry: showsCameraRawGeometry = shown
        case .calibration: showsCameraRawCalibration = shown
        }
    }
}

extension EditorSession {
    /// Puts one section of the open Camera Raw panel back to its defaults. The section shows again, since its eye
    /// only appears while it changes something: left hidden, the next change to it would be made unseen.
    func resetCameraRaw(_ group: CameraRawGroup) {
        guard let edit = filterEdit, edit.kind == .cameraRaw, !edit.committing else { return }
        var settings = edit.settings
        settings.cameraRaw = settings.cameraRaw.resetting(group)
        edit.setShows(group, true)
        if group == .mixer { edit.cameraRawPointIndex = 0 }
        if group == .geometry {
            edit.cameraRawGuideDraft = nil
            edit.drawingCameraRawGeometryGuide = false
            edit.cameraRawUprightDetectionAttempted = false
            edit.cameraRawManualGuides = nil
            edit.drawingCameraRawHorizonReference = false
            edit.cameraRawHorizonReferenceDraft = nil
            edit.cameraRawHorizonDrawingMode = nil
            edit.drawingCameraRawPerspectiveTool = false
            edit.cameraRawPerspectiveDraft = nil
            edit.cameraRawPerspectiveCornerDraft = nil
            edit.cameraRawPerspectiveDragTarget = nil
            edit.cameraRawPerspectiveDragOriginalPoint = nil
            edit.movesCameraRawMiniatureFocus = false
            edit.cameraRawMiniatureDragOriginalCenter = nil
        }
        updateFilter(settings, preview: edit.preview)
    }

    // MARK: - Camera Raw presets

    /// Saves the current Camera Raw settings as a named preset, affecting only the given groups.
    @discardableResult
    func saveCameraRawPreset(name: String, affects: Set<CameraRawGroup>) -> CameraRawPreset? {
        guard let edit = filterEdit, edit.kind == .cameraRaw, !edit.committing else { return nil }
        do {
            return try cameraRawPresets.save(name: name, affects: affects, settings: edit.settings.cameraRaw)
        } catch {
            brushError = error.localizedDescription
            return nil
        }
    }

    /// Applies `preset` to the open Camera Raw settings, replacing only the groups it carries.
    func applyCameraRawPreset(_ preset: CameraRawPreset) {
        guard let edit = filterEdit, edit.kind == .cameraRaw, !edit.committing else { return }
        var settings = edit.settings
        cameraRawPresets.apply(preset, to: &settings.cameraRaw)
        edit.settings = settings
        updateFilter(settings, preview: edit.preview)
    }

    /// Renames an existing preset.
    func renameCameraRawPreset(_ id: UUID, to name: String) {
        do { try cameraRawPresets.rename(id, to: name) }
        catch { brushError = error.localizedDescription }
    }

    /// Deletes a preset.
    func deleteCameraRawPreset(_ id: UUID) {
        do { try cameraRawPresets.delete(id) }
        catch { brushError = error.localizedDescription }
    }

    /// Returns a copy of `preset` under a new name.
    func duplicateCameraRawPreset(_ id: UUID, named name: String) -> CameraRawPreset? {
        do { return try cameraRawPresets.duplicate(id, named: name) }
        catch { brushError = error.localizedDescription; return nil }
    }

    /// Exports a preset to `url` as a `.compositorpreset` file.
    func exportCameraRawPreset(_ preset: CameraRawPreset, to url: URL) {
        do { try cameraRawPresets.export(preset, to: url) }
        catch { brushError = error.localizedDescription }
    }

    /// Imports a preset from `url`. Returns the new preset or nil on failure.
    func importCameraRawPreset(from url: URL) -> CameraRawPreset? {
        do { return try cameraRawPresets.importPreset(from: url) }
        catch { brushError = error.localizedDescription; return nil }
    }
}
