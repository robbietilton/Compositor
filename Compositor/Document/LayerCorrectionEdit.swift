import CoreGraphics
import Foundation

extension EditorSession {
    /// Message when a destructive pixel edit would discard an editable correction stack / ReShape.
    func correctionStackDestructiveRefusal(for layer: ImageLayer) -> String? {
        if layer.correctionStack != nil {
            return "“\(layer.name)” has an editable geometry correction stack. Bake corrections before painting or applying filters."
        }
        return reshapeDestructiveRefusal(for: layer)
    }

    /// Builds a stack from the layer without writing (caller installs inside an undo entry).
    func makeCorrectionStack(for layer: ImageLayer) throws -> LayerCorrectionStack {
        if var stack = layer.correctionStack {
            try stack.validatePrecision()
            return stack
        }
        if let reshape = layer.reshape {
            var stack = LayerCorrectionStack.fromReshape(reshape)
            try stack.validatePrecision()
            return stack
        }
        guard let asset = layer.asset else {
            // A blank RAW-backed layer (no developed asset yet) is still 16-bit:
            // correction stacks require 8-bit, so reject with deepOrHDR rather
            // than a generic "no image" error.
            if let rawDev = layer.rawDevelopment, rawDev.developedBitsPerComponent > 8 {
                throw LayerCorrectionError.deepOrHDR
            }
            throw LayerCorrectionError.unsupported("The layer has no image to correct.")
        }
        if let deep = asset.deep {
            guard deep.bitsPerComponent == 16 else { throw LayerCorrectionError.deepOrHDR }
            return LayerCorrectionStack(source: asset, nodes: [])
        }
        guard asset.image.bitsPerComponent <= 8 else { throw LayerCorrectionError.deepOrHDR }
        return LayerCorrectionStack(source: asset, nodes: [])
    }

    func addCorrection(kind: LayerCorrectionKind, layerID: UUID? = nil,
                       cameraRaw: CameraRawGeometryBackendSettings = CameraRawGeometryBackendSettings(),
                       cameraRawFull: CameraRawSettings = CameraRawSettings(),
                       meshPreset: MeshWarpGrid.Preset = .points8) throws {
        let id = layerID ?? activeLayerID
        guard canEditLayers, let id,
              let index = document?.layers.firstIndex(where: { $0.id == id }),
              var layer = document?.layers[index] else {
            throw LayerCorrectionError.missingNode
        }
        var stack = try makeCorrectionStack(for: layer)

        let node: LayerCorrectionNode
        switch kind {
        case .cameraRawGeometry:
            if LayerCorrectionStack.usesExpand(cameraRaw), stack.hasReshape {
                throw LayerCorrectionError.expandWithReshape
            }
            if stack.hasCameraRawGeometry {
                throw LayerCorrectionError.unsupported("This stack already has a Camera Raw geometry correction.")
            }
            node = .cameraRawGeometry(cameraRaw)
        case .cameraRawFull:
            let settings = cameraRawFull.normalized
            guard settings.isValid else {
                throw LayerCorrectionError.malformed("cameraRawFull settings")
            }
            if settings.geometry.framingMode == .expandToFit, stack.hasReshape {
                throw LayerCorrectionError.expandWithReshape
            }
            if stack.hasCameraRawFull {
                throw LayerCorrectionError.unsupported("This stack already has a Camera Raw correction.")
            }
            var grainSeed: UInt32?
            var lensBlurDepth: DepthMap?
            if let edit = filterEdit, edit.kind == .cameraRaw, edit.layerID == id,
               edit.cameraRawTargetNodeID == nil {
                grainSeed = edit.seed
                let blur = edit.settings.cameraRaw.optics.lensBlur
                if blur.needsDepth, let depth = edit.lensBlurDepth, depth.isValidForLensBlur {
                    lensBlurDepth = depth
                }
                if !cameraRawFull.isIdentity {
                    node = .cameraRawFull(cameraRawFull, grainSeed: grainSeed, lensBlurDepth: lensBlurDepth)
                } else {
                    node = .cameraRawFull(edit.renderSettings().cameraRaw,
                                          grainSeed: grainSeed, lensBlurDepth: lensBlurDepth)
                }
                beginEdit("Add Correction")
                defer { endEdit() }
                stack.nodes.append(node)
                stack.bumpRevision()
                try commitCorrectionStack(stack, on: &layer, index: index, expandPlacement: true)
                return
            }
            node = .cameraRawFull(settings, grainSeed: grainSeed, lensBlurDepth: lensBlurDepth)
        case .reshape:
            if stack.hasReshape {
                throw LayerCorrectionError.unsupported("This stack already has a ReShape correction.")
            }
            let input = try LayerCorrectionRenderer.renderCopy(
                stack, options: renderOptions(layer: layer, stackSource: stack.source))
            guard let mesh = MeshWarpGrid.identity(pointColumns: meshPreset.rawValue,
                                                   pointRows: meshPreset.rawValue,
                                                   stickyBorders: true, propagation: 0.25) else {
                throw LayerCorrectionError.malformed("identity mesh")
            }
            node = .reshape(mesh: mesh, imageWidth: input.image.width, imageHeight: input.image.height)
        }

        beginEdit("Add Correction")
        defer { endEdit() }
        stack.nodes.append(node)
        stack.bumpRevision()
        try commitCorrectionStack(stack, on: &layer, index: index, expandPlacement: true)
    }

    func editCorrection(nodeID: UUID, layerID: UUID? = nil,
                        update: (inout LayerCorrectionNode) -> Void) throws {
        let id = layerID ?? activeLayerID
        guard canEditLayers, let id,
              let index = document?.layers.firstIndex(where: { $0.id == id }),
              var layer = document?.layers[index],
              var stack = layer.correctionStack,
              let nodeIndex = stack.nodes.firstIndex(where: { $0.id == nodeID }) else {
            throw LayerCorrectionError.missingNode
        }
        beginEdit("Edit Correction")
        defer { endEdit() }
        update(&stack.nodes[nodeIndex])
        switch stack.nodes[nodeIndex].kind {
        case .cameraRawGeometry:
            stack.nodes[nodeIndex].cameraRaw = stack.nodes[nodeIndex].cameraRaw.normalized
            if LayerCorrectionStack.usesExpand(stack.nodes[nodeIndex].cameraRaw), stack.hasReshape {
                throw LayerCorrectionError.expandWithReshape
            }
        case .cameraRawFull:
            let settings = stack.nodes[nodeIndex].cameraRawFull.normalized
            guard settings.isValid else {
                throw LayerCorrectionError.malformed("cameraRawFull settings")
            }
            stack.nodes[nodeIndex].cameraRawFull = settings
            if settings.geometry.framingMode == .expandToFit, stack.hasReshape {
                throw LayerCorrectionError.expandWithReshape
            }
        case .reshape:
            break
        }
        stack.invalidateFromIndex(nodeIndex)
        try commitCorrectionStack(stack, on: &layer, index: index, expandPlacement: true)
    }

    /// Edits one full Camera Raw parameter group (or arbitrary settings mutation).
    func editCameraRawFull(nodeID: UUID, layerID: UUID? = nil,
                           update: (inout CameraRawSettings) -> Void) throws {
        try editCorrection(nodeID: nodeID, layerID: layerID) { node in
            guard node.kind == .cameraRawFull else { return }
            update(&node.cameraRawFull)
        }
    }

    func resetCameraRawGroup(nodeID: UUID, group: CameraRawCorrectionGroup, layerID: UUID? = nil) throws {
        try editCorrection(nodeID: nodeID, layerID: layerID) { $0.resetCameraRawGroup(group) }
    }

    func setCorrectionEnabled(nodeID: UUID, enabled: Bool, layerID: UUID? = nil) throws {
        try editCorrection(nodeID: nodeID, layerID: layerID) { $0.enabled = enabled }
    }

    func resetCorrection(nodeID: UUID, layerID: UUID? = nil) throws {
        try editCorrection(nodeID: nodeID, layerID: layerID) { $0.resetParameters() }
    }

    func removeCorrection(nodeID: UUID, layerID: UUID? = nil) throws {
        let id = layerID ?? activeLayerID
        guard canEditLayers, let id,
              let index = document?.layers.firstIndex(where: { $0.id == id }),
              var layer = document?.layers[index],
              var stack = layer.correctionStack,
              let nodeIndex = stack.nodes.firstIndex(where: { $0.id == nodeID }) else {
            throw LayerCorrectionError.missingNode
        }
        beginEdit("Remove Correction")
        defer { endEdit() }
        stack.nodes.remove(at: nodeIndex)
        stack.bumpRevision()
        if stack.nodes.isEmpty {
            // Empty stack: restore immutable source as display and clear stack/reshape.
            let source = stack.source
            var edited = try layerByEditingPixels(layer, asset: source, transform: layer.transform, mask: layer.mask)
            edited.correctionStack = nil
            edited.reshape = nil
            document?.layers[index] = edited
            correctionGPUContext.invalidateAll()
        } else {
            try commitCorrectionStack(stack, on: &layer, index: index, expandPlacement: true)
        }
    }

    func reorderCorrection(nodeID: UUID, before beforeID: UUID?, layerID: UUID? = nil) throws {
        let id = layerID ?? activeLayerID
        guard canEditLayers, let id,
              let index = document?.layers.firstIndex(where: { $0.id == id }),
              var layer = document?.layers[index],
              var stack = layer.correctionStack else {
            throw LayerCorrectionError.missingNode
        }
        switch stack.canReorder(from: nodeID, toBefore: beforeID) {
        case .failure(let error): throw error
        case .success:
            break
        }
        guard let fromIndex = stack.nodes.firstIndex(where: { $0.id == nodeID }) else {
            throw LayerCorrectionError.missingNode
        }
        beginEdit("Reorder Correction")
        defer { endEdit() }
        let node = stack.nodes.remove(at: fromIndex)
        if let beforeID, let target = stack.nodes.firstIndex(where: { $0.id == beforeID }) {
            stack.nodes.insert(node, at: target)
        } else {
            stack.nodes.append(node)
        }
        stack.bumpRevision()
        try commitCorrectionStack(stack, on: &layer, index: index, expandPlacement: true)
    }

    /// Bakes one node into the immutable source and removes it from the stack.
    func bakeCorrection(nodeID: UUID, layerID: UUID? = nil) throws {
        let id = layerID ?? activeLayerID
        guard canEditLayers, let id,
              let index = document?.layers.firstIndex(where: { $0.id == id }),
              var layer = document?.layers[index],
              var stack = layer.correctionStack,
              let nodeIndex = stack.nodes.firstIndex(where: { $0.id == nodeID }) else {
            throw LayerCorrectionError.missingNode
        }
        beginEdit("Bake Correction")
        defer { endEdit() }
        // Render through the baked node (inclusive), then make that the new source.
        var prefix = stack
        prefix.nodes = Array(stack.nodes.prefix(through: nodeIndex))
        let rendered = try LayerCorrectionRenderer.render(
            &prefix, options: renderOptions(layer: layer, stackSource: stack.source))
        let thumb = try PixelAdjust.thumbnail(of: rendered.image)
        let bakedSource = ImportedImage(image: rendered.image, thumbnail: thumb, name: layer.name)
        var remaining = Array(stack.nodes.suffix(from: nodeIndex + 1))
        // Remap reshape mesh dimensions when they still match the baked output size.
        for i in remaining.indices where remaining[i].kind == .reshape {
            remaining[i].meshImageWidth = bakedSource.image.width
            remaining[i].meshImageHeight = bakedSource.image.height
        }
        correctionGPUContext.invalidateAll()
        if remaining.isEmpty {
            var edited = try layerByEditingPixels(layer, asset: bakedSource, transform: layer.transform, mask: layer.mask)
            if let expansion = rendered.expansion {
                edited.transform = expansion.layerTransform(from: layer.transform)
            }
            edited.correctionStack = nil
            edited.reshape = nil
            document?.layers[index] = edited
        } else {
            var newStack = LayerCorrectionStack(source: bakedSource, nodes: remaining)
            newStack.bumpRevision()
            try commitCorrectionStack(newStack, on: &layer, index: index, expandPlacement: true)
        }
    }

    /// Bakes every correction into ordinary layer pixels.
    func bakeAllCorrections(layerID: UUID? = nil) throws {
        let id = layerID ?? activeLayerID
        guard canEditLayers, let id,
              let index = document?.layers.firstIndex(where: { $0.id == id }),
              var layer = document?.layers[index] else {
            throw LayerCorrectionError.missingNode
        }
        if layer.correctionStack == nil, layer.reshape != nil {
            bakeReshape(layerID: id)
            return
        }
        guard var stack = layer.correctionStack else { return }
        beginEdit("Bake Corrections")
        defer { endEdit() }
        let rendered = try LayerCorrectionRenderer.render(
            &stack, options: renderOptions(layer: layer, stackSource: stack.source))
        let thumb = try PixelAdjust.thumbnail(of: rendered.image)
        let display = ImportedImage(image: rendered.image, thumbnail: thumb, name: layer.name)
        var edited = try layerByEditingPixels(layer, asset: display, transform: layer.transform, mask: layer.mask)
        if let expansion = rendered.expansion {
            edited.transform = expansion.layerTransform(from: layer.transform)
        }
        edited.correctionStack = nil
        edited.reshape = nil
        document?.layers[index] = edited
        correctionGPUContext.invalidateAll()
        if meshWarpEdit?.layerID == id { cancelMeshWarp() }
    }

    /// Re-renders display from the stack without a new undo entry (caller owns history).
    func refreshCorrectionStackDisplay(layerID: UUID) throws {
        guard let index = document?.layers.firstIndex(where: { $0.id == layerID }),
              var layer = document?.layers[index],
              var stack = layer.correctionStack else { return }
        try commitCorrectionStack(stack, on: &layer, index: index, expandPlacement: false)
    }

    fileprivate func renderOptions(useCache: Bool = true,
                                   layer: ImageLayer? = nil,
                                   stackSource: ImportedImage? = nil) -> LayerCorrectionRenderer.Options {
        lensfunDatabase.ensureLoadedForEdit()
        let policy = layer?.correctionStackLensPolicy
            ?? (CameraRawLensCorrectionPolicy.Source.renderedImage, false)
        return LayerCorrectionRenderer.Options(
            preferMetalMesh: true, useCache: useCache, gpuContext: correctionGPUContext,
            lensMetadata: stackSource?.lensMetadata ?? layer?.asset?.lensMetadata,
            lensfunDatabase: lensfunDatabase.database,
            policySource: policy.0,
            appleCorrectionActive: policy.1,
            requireLensBlurDepth: true)
    }

    /// Writes rendered display + synced reshape projection. Caller owns `beginEdit`/`endEdit`.
    func commitCorrectionStack(_ stack: LayerCorrectionStack,
                               on layer: inout ImageLayer,
                               index: Int,
                               expandPlacement: Bool) throws {
        var working = stack
        try working.validatePrecision()
        try working.validateStageDimensions()
        var renderOpts = renderOptions(layer: layer, stackSource: working.source)
        let rendered = try LayerCorrectionRenderer.render(&working, options: renderOpts)
        let display: ImportedImage
        if DeepLayer.isHDR(rendered.image) {
            display = try DeepLayer.wideAsset(rendered.image, name: layer.name)
        } else if rendered.image.bitsPerComponent > 8 {
            display = try DeepLayer.asset(rendered.image, name: layer.name)
        } else {
            let thumb = try PixelAdjust.thumbnail(of: rendered.image)
            display = ImportedImage(image: rendered.image, thumbnail: thumb, name: layer.name)
        }

        let used = (document?.layers ?? []).reduce(0) { total, candidate in
            let assetPixels = candidate.id == layer.id ? 0
                : (candidate.asset.map { $0.image.width * $0.image.height } ?? 0)
            let sourcePixels: Int = {
                if candidate.id == layer.id { return 0 }
                if let stack = candidate.correctionStack {
                    return stack.source.image.width * stack.source.image.height
                }
                return candidate.reshape.map { $0.source.image.width * $0.source.image.height } ?? 0
            }()
            let frames = candidate.gifAnimation?.framePixels.values
                .reduce(0) { $0 + $1.image.width * $1.image.height } ?? 0
            return total + assetPixels + sourcePixels + frames
        }
        let needed = display.image.width * display.image.height
            + working.source.image.width * working.source.image.height
        guard needed <= DocumentLimits.documentPixelBudget - used else {
            throw LayerCorrectionError.budget("document megapixel limit")
        }

        var transform = layer.transform
        if expandPlacement, let expansion = rendered.expansion {
            transform = expansion.layerTransform(from: layer.transform)
        }
        var edited = try layerByEditingPixels(layer, asset: display, transform: transform, mask: layer.mask)
        edited.correctionStack = working
        edited.reshape = working.projectedReshape
        document?.layers[index] = edited
        brushRevision += 1
    }

    /// Installs or updates a reshape node from a MeshWarp edit commit, preserving other nodes.
    func applyMeshWarpIntoCorrectionStack(edit: MeshWarpEdit, mesh: MeshWarpGrid,
                                          display: ImportedImage, source: ImportedImage,
                                          layer: ImageLayer, index: Int) throws {
        var stack: LayerCorrectionStack
        if let existing = layer.correctionStack {
            stack = existing
            // Source must remain the stack's immutable original. MeshWarpEdit may be sampling an
            // upstream stage image; never replace stack.source with that intermediate.
        } else {
            stack = LayerCorrectionStack(source: source, nodes: [])
        }

        if let reshapeIndex = stack.nodes.firstIndex(where: { $0.kind == .reshape }) {
            stack.nodes[reshapeIndex].mesh = mesh
            stack.nodes[reshapeIndex].meshImageWidth = source.image.width
            stack.nodes[reshapeIndex].meshImageHeight = source.image.height
            stack.nodes[reshapeIndex].enabled = true
            stack.invalidateFromIndex(reshapeIndex)
        } else {
            let node = LayerCorrectionNode.reshape(mesh: mesh,
                                                   imageWidth: source.image.width,
                                                   imageHeight: source.image.height)
            stack.nodes.append(node)
            stack.bumpRevision()
        }

        // When the stack has upstream Camera Raw, MeshWarpEdit's originalImage is the upstream
        // output, not the immutable stack source. In that case mesh dims match upstream output;
        // keep stack.source as the true original and set mesh dims to the edit image size.
        if stack.hasAnyCameraRaw,
           let reshapeIndex = stack.nodes.firstIndex(where: { $0.kind == .reshape }) {
            stack.nodes[reshapeIndex].meshImageWidth = edit.width
            stack.nodes[reshapeIndex].meshImageHeight = edit.height
        }

        var mutable = layer
        // Prefer provided display when stack is reshape-only (avoids double raster).
        if stack.nodes.count == 1, stack.nodes[0].kind == .reshape {
            var edited = try layerByEditingPixels(layer, asset: display, transform: layer.transform, mask: layer.mask)
            edited.correctionStack = stack
            edited.reshape = LayerReshape(mesh: mesh, source: stack.source)
            document?.layers[index] = edited
            return
        }
        try commitCorrectionStack(stack, on: &mutable, index: index, expandPlacement: false)
    }
}
