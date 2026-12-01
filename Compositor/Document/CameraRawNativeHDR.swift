import CoreGraphics

extension CameraRawSettings {
    func applyNativeHDRGradeReturningExpansion(_ deep: CGImage, scale: CGFloat = 1, seed: UInt32 = 0,
                                             brightness known: CameraRawTables.Brightness? = nil,
                                             lensBlurDepth: DepthMap? = nil,
                                             lensMetadata: LensMetadata? = nil, lensfunDatabase: LensfunDatabase? = nil,
                                             policySource: CameraRawLensCorrectionPolicy.Source = .renderedImage,
                                             appleCorrectionActive: Bool = false,
                                             failOnMissingDepthFocus: Bool = false,
                                             selection: SelectionClip? = nil,
                                             pixelToDocument: CGAffineTransform = .identity,
                                             trace: CameraRawRenderTrace? = nil) throws -> CameraRawNativeGradeResult {
        let settings = normalized
        guard DeepLayer.isHDR(deep) else { throw ProjectError.invalid }
        let plan = CameraRawGradePlan.make(settings: settings, sourceIsHDR: true)
        guard plan.route == .nativeHDR, plan.legacyReason == nil else {
            throw LayerCorrectionError.unsupported("HDR Camera Raw does not support \(plan.legacyReason ?? "this configuration").")
        }
        let pixelScale = scale > 0 ? Double(scale) : 1
        if settings.detail.adjusts { _ = MetalNonlocalMeans.installed }
        trace?.route = CameraRawGradePlan.Route.nativeHDR.rawValue
        trace?.legacyReason = nil
        trace?.width = deep.width
        trace?.height = deep.height
        trace?.bitsPerComponent = deep.bitsPerComponent
        if trace?.wantsChecksums == true, trace?.inputChecksum == nil {
            trace?.inputChecksum = CameraRawRenderTrace.checksumHDRLogical(deep)
        }
        var geometryExpansion: CameraRawGeometryExpansion?
        var working = deep
        let lensBlur = settings.optics.lensBlur
        var lensBlurAppliedEarly = false
        if lensBlur.focusMode == .depthFocus, !lensBlur.isIdentity {
            trace?.note(.lensBlur)
            if lensBlurDepth?.isValidForLensBlur ?? false {
                if let blurred = try? CameraRawNativeLensBlur.apply(working, settings: lensBlur, scale: scale,
                                                                    depth: lensBlurDepth) {
                    working = blurred
                    lensBlurAppliedEarly = true
                    camera_raw_native_stage_lens_blur()
                }
            } else if failOnMissingDepthFocus {
                throw LayerCorrectionError.unsupported(
                    "Depth Focus needs a depth estimate for this picture. Prepare the depth model or wait until it finishes.")
            } else {
                fputs("[CameraRawTrace] lensBlur requested but omitted: depth unavailable\n", stderr)
                fflush(stderr)
            }
        }
        if let lensMetadata, let lensfunDatabase {
            let resolution = CameraRawLensfun.resolve(settings: settings.optics.lensProfile, metadata: lensMetadata,
                                                      database: lensfunDatabase, policySource: policySource,
                                                      appleCorrectionActive: appleCorrectionActive)
            if let correction = resolution.correction {
                working = try CameraRawLensfun.apply(working, correction: correction)
            }
        }
        let distortionK = settings.optics.distortionK(profileStrength: PixelFilter.lensStrength)
        if distortionK != 0, !settings.optics.enableLensProfile {
            working = try Self.applyLensDistort(working, k: distortionK)
        }
        if settings.adjustsGeometry {
            let geometry = CameraRawPerspectiveTools.applying(settings.perspectiveTools, to: settings.geometry)
            let horizonDegrees = CameraRawGeometryBackend.horizonDegrees(
                settings: CameraRawGeometryBackendSettings(geometry: geometry, horizon: settings.horizon,
                                                         perspectiveTools: settings.perspectiveTools,
                                                         crop: settings.crop, miniature: settings.miniature),
                width: working.width, height: working.height,
                automaticAngle: settings.automaticHorizonAngle)
            let geometryResult = try geometry.applyResult(working, horizonDegrees: horizonDegrees)
            working = geometryResult.image
            if let expansion = geometryResult.expansion { geometryExpansion = expansion }
            if !settings.crop.isNoCrop,
               let crop = try CameraRawGeometryCrop.plan(request: settings.crop, image: working,
                                                         originalSize: CGSize(width: deep.width, height: deep.height)),
               crop.width < CGFloat(working.width) - 0.5 || crop.height < CGFloat(working.height) - 0.5,
               let cropped = working.cropping(to: crop) {
                working = cropped
            }
            if !settings.miniature.isIdentity {
                working = try CameraRawMiniature.apply(working, settings: settings.miniature, scale: scale)
            }
        }
        if !lensBlurAppliedEarly && !lensBlur.isIdentity && lensBlur.focusMode != .depthFocus {
            trace?.note(.lensBlur)
            if let blurred = try? CameraRawNativeLensBlur.apply(working, settings: lensBlur, scale: scale,
                                                                depth: lensBlur.focusMode == .depthFocus ? lensBlurDepth : nil) {
                working = blurred
                camera_raw_native_stage_lens_blur()
            }
        }
        noteHDRTraceStages(settings: settings, trace: trace)
        var built = hdrGradeParams(scale: scale, imageWidth: working.width, imageHeight: working.height, seed: seed)
        let context = try DeepLayer.hdr(working)
        guard let data = context.data else { throw ExportError.render }
        try withExtendedLifetime((built.shadowCoefficients, context)) {
            var params = built.params
            built.shadowCoefficients?.withUnsafeBufferPointer { buffer in
                params.shadows_coefficients = buffer.baseAddress
            }
            camera_raw_hdr_grade(data.assumingMemoryBound(to: UInt16.self), context.bytesPerRow,
                                   working.width, working.height, &params)
        }
        guard var graded = context.makeImage() else { throw ExportError.render }
        if settings.adjustsLocalMasks {
            graded = try CameraRawLocalMaskRenderer.applying(settings.appliedLocalMasks, to: graded, settings: settings,
                                                           inputWidth: deep.width, inputHeight: deep.height)
        }
        if let selection {
            graded = try PixelAdjust.blend(graded, over: deep, through: selection, pixelToDocument: pixelToDocument,
                                           isMask: false, sixteenBit: true)
        }
        trace?.recordHDRChecksums(input: deep, output: graded)
        trace?.outputIdentity = "\(ObjectIdentifier(graded))"
        return CameraRawNativeGradeResult(image: graded, expansion: geometryExpansion)
    }

    func applyNativeHDRGrade(_ deep: CGImage, scale: CGFloat = 1, seed: UInt32 = 0,
                             brightness known: CameraRawTables.Brightness? = nil,
                             lensBlurDepth: DepthMap? = nil,
                             lensMetadata: LensMetadata? = nil, lensfunDatabase: LensfunDatabase? = nil,
                             policySource: CameraRawLensCorrectionPolicy.Source = .renderedImage,
                             appleCorrectionActive: Bool = false,
                             failOnMissingDepthFocus: Bool = false,
                             selection: SelectionClip? = nil,
                             pixelToDocument: CGAffineTransform = .identity,
                             trace: CameraRawRenderTrace? = nil) throws -> CGImage {
        try applyNativeHDRGradeReturningExpansion(deep, scale: scale, seed: seed, brightness: known,
                                                lensBlurDepth: lensBlurDepth, lensMetadata: lensMetadata,
                                                lensfunDatabase: lensfunDatabase, policySource: policySource,
                                                appleCorrectionActive: appleCorrectionActive,
                                                failOnMissingDepthFocus: failOnMissingDepthFocus,
                                                selection: selection, pixelToDocument: pixelToDocument,
                                                trace: trace).image
    }

    private func noteHDRTraceStages(settings: CameraRawSettings, trace: CameraRawRenderTrace?) {
        guard let trace else { return }
        if settings.calibration.adjusts { trace.note(.calibration) }
        if settings.shadows != 0 { trace.note(.shadows) }
        if settings.adjustsCurve || settings.adjustsMixer || settings.adjustsGrading { trace.note(.foldedColor) }
        if !settings.mixer.points.isEmpty { trace.note(.pointColor) }
        if settings.adjustsGrading { trace.note(.grading) }
        if settings.texture != 0 || settings.clarity != 0 { trace.note(.textureClarity) }
        if settings.dehaze != 0 { trace.note(.dehaze) }
        if settings.glow > 0 { trace.note(.glow) }
        if settings.vignetteAmount != 0 { trace.note(.vignette) }
        if settings.grainAmount > 0 { trace.note(.grain) }
        if settings.detail.adjusts { trace.note(.detail) }
    }
}