import CoreGraphics
import Foundation

/// Evaluates a `LayerCorrectionStack` from the immutable source. Stage caches are reused when a
/// node and all upstream nodes are unchanged (`revision` + cache entries).
///
/// Mesh stages prefer a resident `LayerCorrectionGPUContext` when supplied; otherwise they fall
/// back to one-shot `MeshWarpRenderer` / CPU. Metal usage is recorded from actual command completion,
/// never inferred from device presence alone.
nonisolated enum LayerCorrectionRenderer {
    nonisolated struct Options: Sendable {
        var preferMetalMesh: Bool = true
        /// When true, reuse `stack.stageCache` entries that match the current revision.
        var useCache: Bool = true
        /// Session-owned resident GPU working set. Not serializable.
        var gpuContext: LayerCorrectionGPUContext? = nil
        /// When true and Metal is available, fail instead of silently falling back to CPU for mesh.
        var requireMetalMeshWhenAvailable: Bool = false
        var lensMetadata: LensMetadata? = nil
        var lensfunDatabase: LensfunDatabase? = nil
        var policySource: CameraRawLensCorrectionPolicy.Source = .renderedImage
        var appleCorrectionActive: Bool = false
        /// Stack renders refuse Depth Focus when depth cannot be resolved.
        var requireLensBlurDepth: Bool = false
    }

    /// Image after all enabled nodes before `nodeID`, or the stack evaluation source when none apply.
    static func imageBeforeNode(_ stack: LayerCorrectionStack, nodeID: UUID,
                                options: Options = Options()) throws -> CGImage {
        guard let end = stack.nodes.firstIndex(where: { $0.id == nodeID }) else {
            throw LayerCorrectionError.missingNode
        }
        let prefixNodes = stack.nodes.prefix(end).filter(\.enabled)
        guard !prefixNodes.isEmpty else {
            return try LayerCorrectionStack.evaluationSource(stack.source)
        }
        var prefix = stack
        prefix.nodes = Array(prefixNodes)
        let result = try renderCopy(prefix, options: options)
        return result.image
    }

    private static func resolveLensBlurDepth(for settings: CameraRawSettings,
                                             current: CGImage,
                                             stored: DepthMap?,
                                             requireDepth: Bool,
                                             reinfer: Bool) throws -> DepthMap? {
        let blur = settings.optics.lensBlur.normalized
        guard blur.focusMode == .depthFocus, !blur.isIdentity else { return stored }
        if let map = stored, map.isValidForLensBlur { return map }
        if reinfer, DepthModel.isReady, let inferred = DepthModel.depth(for: current), inferred.isValidForLensBlur {
            return inferred
        }
        if requireDepth {
            throw LayerCorrectionError.unsupported(
                "Depth Focus needs a depth estimate for this picture. Prepare the depth model or wait until it finishes.")
        }
        return nil
    }

    static func render(_ stack: inout LayerCorrectionStack,
                       options: Options = Options()) throws -> LayerCorrectionRenderResult {
        try stack.validatePrecision()
        try stack.validateStageDimensions()

        var current = try LayerCorrectionStack.evaluationSource(stack.source)
        var expansion: CameraRawGeometryExpansion?
        var usedMetal = false
        var cacheHits = 0
        var stagesRendered = 0
        var timings: [LayerCorrectionRenderResult.StageTiming] = []

        for nodeIndex in stack.nodes.indices where stack.nodes[nodeIndex].enabled {
            let node = stack.nodes[nodeIndex]
            if options.useCache,
               let cached = stack.stageCache[node.id],
               cached.revision == stack.revision,
               cached.inputWidth == current.width,
               cached.inputHeight == current.height,
               cached.image.width == cached.outputWidth,
               cached.image.height == cached.outputHeight {
                current = cached.image
                expansion = cached.expansion ?? expansion
                cacheHits += 1
                timings.append(.init(nodeID: node.id, kind: node.kind, milliseconds: 0,
                                     usedMetal: false, cacheHit: true))
                continue
            }

            let started = CFAbsoluteTimeGetCurrent()
            var timing = LayerCorrectionRenderResult.StageTiming(
                nodeID: node.id, kind: node.kind, milliseconds: 0, usedMetal: false, cacheHit: false)
            let output: CGImage
            var stageExpansion: CameraRawGeometryExpansion?

            switch node.kind {
            case .cameraRawGeometry:
                if node.usesExpandToFit, stack.hasReshape {
                    throw LayerCorrectionError.expandWithReshape
                }
                let applied = try CameraRawGeometryBackend.apply(current, settings: node.cameraRaw)
                output = applied.image
                stageExpansion = applied.expansion
                timing.fallbackReason = "Camera Raw geometry (CPU)"

            case .cameraRawFull:
                if node.usesExpandToFit, stack.hasReshape {
                    throw LayerCorrectionError.expandWithReshape
                }
                if DeepLayer.isHDR(current) {
                    let settings = node.cameraRawFull.normalized
                    let plan = CameraRawGradePlan.make(settings: settings, sourceIsHDR: true)
                    guard plan.route == .nativeHDR, plan.legacyReason == nil else {
                        throw LayerCorrectionError.precision(
                            "HDR Camera Raw full node is not supported (\(plan.legacyReason ?? "unsupported")).")
                    }
                    let resolvedDepth = try resolveLensBlurDepth(
                        for: settings, current: current,
                        stored: stack.nodes[nodeIndex].lensBlurDepth,
                        requireDepth: options.requireLensBlurDepth,
                        reinfer: options.requireLensBlurDepth)
                    if resolvedDepth != stack.nodes[nodeIndex].lensBlurDepth {
                        stack.nodes[nodeIndex].lensBlurDepth = resolvedDepth
                    }
                    let graded = try settings.applyNativeHDRGradeReturningExpansion(
                        current, seed: node.grainSeed ?? 0,
                        lensBlurDepth: resolvedDepth,
                        lensMetadata: options.lensMetadata,
                        lensfunDatabase: options.lensfunDatabase,
                        policySource: options.policySource,
                        appleCorrectionActive: options.appleCorrectionActive,
                        failOnMissingDepthFocus: options.requireLensBlurDepth)
                    output = graded.image
                    stageExpansion = graded.expansion
                    timing.fallbackReason = "Camera Raw full (native HDR)"
                } else if current.bitsPerComponent == 16, !DeepLayer.isHDR(current) {
                    let settings = node.cameraRawFull.normalized
                    let plan = CameraRawGradePlan.make(settings: settings)
                    guard plan.route == .native16 else {
                        throw LayerCorrectionError.precision(
                            "Camera Raw full node is not native 16-bit (\(plan.legacyReason ?? "unsupported")).")
                    }
                    let resolvedDepth = try resolveLensBlurDepth(
                        for: settings, current: current,
                        stored: stack.nodes[nodeIndex].lensBlurDepth,
                        requireDepth: options.requireLensBlurDepth,
                        reinfer: options.requireLensBlurDepth)
                    if resolvedDepth != stack.nodes[nodeIndex].lensBlurDepth {
                        stack.nodes[nodeIndex].lensBlurDepth = resolvedDepth
                    }
                    let graded = try settings.applyNativeSixteenBitGradeReturningExpansion(
                        current, seed: node.grainSeed ?? 0,
                        lensBlurDepth: resolvedDepth,
                        lensMetadata: options.lensMetadata,
                        lensfunDatabase: options.lensfunDatabase,
                        policySource: options.policySource,
                        appleCorrectionActive: options.appleCorrectionActive,
                        failOnMissingDepthFocus: options.requireLensBlurDepth)
                    output = graded.image
                    stageExpansion = graded.expansion
                    timing.fallbackReason = "Camera Raw full (native 16-bit)"
                } else {
                    let settings = node.cameraRawFull.normalized
                    let resolvedDepth = try resolveLensBlurDepth(
                        for: settings, current: current,
                        stored: stack.nodes[nodeIndex].lensBlurDepth,
                        requireDepth: options.requireLensBlurDepth,
                        reinfer: options.requireLensBlurDepth)
                    if resolvedDepth != stack.nodes[nodeIndex].lensBlurDepth {
                        stack.nodes[nodeIndex].lensBlurDepth = resolvedDepth
                    }
                    let applied = try settings.applyResult(
                        current, seed: node.grainSeed ?? 0, usesGPU: false,
                        lensMetadata: options.lensMetadata, lensfunDatabase: options.lensfunDatabase,
                        policySource: options.policySource,
                        appleCorrectionActive: options.appleCorrectionActive,
                        lensBlurDepth: resolvedDepth)
                    output = applied.image
                    stageExpansion = applied.expansion
                    timing.fallbackReason = "Camera Raw full (CPU Filter path)"
                }

            case .reshape:
                guard let mesh = node.mesh else {
                    throw LayerCorrectionError.malformed("reshape missing mesh")
                }
                guard node.meshImageWidth == current.width,
                      node.meshImageHeight == current.height else {
                    throw LayerCorrectionError.invalidDimensions(
                        "reshape \(node.meshImageWidth)×\(node.meshImageHeight) vs \(current.width)×\(current.height)")
                }
                if mesh.isIdentity {
                    output = current
                    timing.fallbackReason = "identity mesh"
                } else if options.preferMetalMesh {
                    let warped: CGImage
                    if let gpu = options.gpuContext {
                        var sample = LayerCorrectionGPUContext.MeshSample()
                        guard let image = gpu.apply(source: current, mesh: mesh, sample: &sample) else {
                            throw LayerCorrectionError.unsupported("ReShape could not render the mesh.")
                        }
                        warped = image
                        timing.usedMetal = sample.usedMetal
                        timing.metalAvailable = sample.metalAvailable
                        timing.fallbackReason = sample.fallbackReason
                        timing.sourceUploadMilliseconds = sample.sourceUploadMilliseconds
                        timing.triangleUploadMilliseconds = sample.triangleUploadMilliseconds
                        timing.kernelMilliseconds = sample.kernelMilliseconds
                        timing.gpuMilliseconds = sample.gpuMilliseconds
                        timing.syncMilliseconds = sample.syncMilliseconds
                        timing.readbackMilliseconds = sample.readbackMilliseconds
                        timing.allocationMilliseconds = sample.allocationMilliseconds
                    } else {
                        var sample = MeshWarpRenderer.Sample()
                        guard let image = MeshWarpRenderer.apply(source: current, mesh: mesh, sample: &sample) else {
                            throw LayerCorrectionError.unsupported("ReShape could not render the mesh.")
                        }
                        warped = image
                        timing.usedMetal = sample.usedMetal
                        timing.metalAvailable = MetalMeshWarp.shared != nil
                        timing.fallbackReason = sample.usedMetal ? nil : "one-shot MeshWarpRenderer CPU/Metal fail"
                        timing.sourceUploadMilliseconds = sample.uploadMilliseconds
                        timing.triangleUploadMilliseconds = sample.triangleUploadMilliseconds
                        timing.kernelMilliseconds = sample.kernelMilliseconds
                        timing.gpuMilliseconds = sample.gpuMilliseconds
                        timing.readbackMilliseconds = sample.readbackMilliseconds
                    }
                    if options.requireMetalMeshWhenAvailable,
                       MetalMeshWarp.shared != nil,
                       !timing.usedMetal {
                        throw LayerCorrectionError.unsupported(
                            "Metal mesh expected but fell back (\(timing.fallbackReason ?? "unknown")).")
                    }
                    output = warped
                } else {
                    var rasterTiming = MeshWarpRaster.Timing()
                    guard let warped = MeshWarpRaster.apply(source: current, mesh: mesh, timing: &rasterTiming) else {
                        throw LayerCorrectionError.unsupported("ReShape CPU raster failed.")
                    }
                    output = warped
                    timing.fallbackReason = "preferMetalMesh=false (CPU MeshWarpRaster)"
                    timing.kernelMilliseconds = rasterTiming.milliseconds
                }
            }

            timing.milliseconds = (CFAbsoluteTimeGetCurrent() - started) * 1000
            usedMetal = usedMetal || timing.usedMetal
            stagesRendered += 1
            timings.append(timing)

            stack.storeStage(LayerCorrectionStack.CachedStage(
                revision: stack.revision,
                image: output,
                expansion: stageExpansion,
                inputWidth: current.width,
                inputHeight: current.height,
                outputWidth: output.width,
                outputHeight: output.height
            ), for: node.id)
            current = output
            if let stageExpansion { expansion = stageExpansion }
        }

        return LayerCorrectionRenderResult(image: current, expansion: expansion, usedMetal: usedMetal,
                                           cacheHits: cacheHits, stagesRendered: stagesRendered,
                                           timings: timings)
    }

    /// Renders without mutating the caller's cache dictionary (uses a copy).
    static func renderCopy(_ stack: LayerCorrectionStack,
                           options: Options = Options()) throws -> LayerCorrectionRenderResult {
        var copy = stack
        return try render(&copy, options: options)
    }
}
