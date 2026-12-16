import AppKit

/// Offsets in document pixels. Four corners carry the surface, eight tangents bend its
/// edges, and each intersection can move locally without disturbing the other nodes.
nonisolated struct WarpMesh: Equatable {
    typealias Vector = SIMD2<Double>
    static let corners = [0, 3, 12, 15]
    static let anchors = [0, 3, 12, 15, 0, 12, 3, 15]
    static let ends = [3, 0, 15, 12, 12, 0, 15, 3]
    private var nodes = Array(repeating: Vector.zero, count: 16)
    private var bends = Array(repeating: Vector.zero, count: 8)
    var pins: Set<Int> = []
    var changed: Bool { nodes.contains { $0 != .zero } || bends.contains { $0 != .zero } }

    /// A bilinear patch plus the deviations of its four cubic Bézier edges from their chords.
    private func base(_ u: Double, _ v: Double) -> Vector {
        func curve(_ i: Int, _ t: Double) -> Vector {
            (bends[i] * (1 - t) + bends[i + 1] * t) * (3 * t * (1 - t))
        }
        let top = nodes[0] * (1 - u) + nodes[3] * u + curve(0, u)
        let bottom = nodes[12] * (1 - u) + nodes[15] * u + curve(2, u)
        return top * (1 - v) + bottom * v + curve(4, v) * (1 - u) + curve(6, v) * u
    }

    private func residuals() -> [Vector] {
        nodes.indices.map { nodes[$0] - base(Double($0 % 4) / 3, Double($0 / 4) / 3) }
    }

    /// Indices 0…15 are intersections, 16…23 are tangent grips. Show grips halfway
    /// to their control points so they don't sit on the intersections of a straight grid.
    func moved(_ index: Int, by delta: Vector) -> Self {
        guard !pins.contains(index) else { return self }
        var result = self
        if index < 16 { result.nodes[index] += delta }
        else { result.bends[index - 16] += delta * 2 }
        if index >= 16 || Self.corners.contains(index) {
            let local = residuals()
            for i in nodes.indices where !Self.corners.contains(i) && !pins.contains(i) {
                result.nodes[i] = result.base(Double(i % 4) / 3, Double(i / 4) / 3) + local[i]
            }
        }
        return result
    }

    func controls(_ transform: LayerTransform) -> [CGPoint] {
        var points = nodes.indices.map { i in
            let p = transform.point(CGPoint(x: Double(i % 4) / 3, y: Double(i / 4) / 3))
            return CGPoint(x: p.x + nodes[i].x, y: p.y + nodes[i].y)
        }
        for i in bends.indices {
            let a = points[Self.anchors[i]], b = points[Self.ends[i]]
            points.append(CGPoint(x: a.x + (b.x - a.x) / 6 + bends[i].x / 2,
                                  y: a.y + (b.y - a.y) / 6 + bends[i].y / 2))
        }
        return points
    }

    /// Smoothstep gives local edits a zero slope at cell boundaries, preserving the
    /// tangents of the underlying patch. The overlay and raster sample this same surface.
    func grid(_ transform: LayerTransform, divisions: Int) -> [CGPoint] {
        let local = residuals()
        func smooth(_ t: Double) -> Double { t * t * (3 - 2 * t) }
        var points: [CGPoint] = []
        points.reserveCapacity((divisions + 1) * (divisions + 1))
        for row in 0...divisions {
            let v = Double(row) / Double(divisions), y = min(2, Int(v * 3))
            let t = smooth(v * 3 - Double(y))
            for column in 0...divisions {
                let u = Double(column) / Double(divisions), x = min(2, Int(u * 3))
                let s = smooth(u * 3 - Double(x)), i = y * 4 + x
                let top = local[i] * (1 - s) + local[i + 1] * s
                let bottom = local[i + 4] * (1 - s) + local[i + 5] * s
                let offset = base(u, v) + top * (1 - t) + bottom * t
                let p = transform.point(CGPoint(x: u, y: v))
                points.append(CGPoint(x: p.x + offset.x, y: p.y + offset.y))
            }
        }
        return points
    }

    func warp(_ image: CGImage, transform: LayerTransform, mask: Bool, limit: CGFloat?, deep: Bool) throws
        -> (image: CGImage, transform: LayerTransform) {
        let divisions = limit == nil ? 144 : 48
        let points = grid(transform, divisions: divisions)
        guard points.allSatisfy({ abs($0.x) <= 1_000_000 && abs($0.y) <= 1_000_000 }) else { throw ProjectError.invalid }
        let xs = points.map(\.x), ys = points.map(\.y)
        let left = floor(xs.min()!), top = floor(ys.min()!)
        let size = CGSize(width: ceil(xs.max()!) - left, height: ceil(ys.max()!) - top)
        guard size.width >= 1, size.height >= 1, size.width <= DocumentLimits.maxSideExtent,
              size.height <= DocumentLimits.maxSideExtent, size.width * size.height <= DocumentLimits.maxSurfaceExtent
        else { throw ProjectError.tooLarge }
        let placed = LayerTransform(origin: CGPoint(x: left, y: top), size: size, sampling: transform.sampling)
        if mask, image.width == 1, image.height == 1 { return (image, placed) }
        let scale = min(1, (limit ?? max(size.width, size.height)) / max(size.width, size.height))
        let w = Int(ceil(size.width * scale)), h = Int(ceil(size.height * scale))
        let hdr = deep && DeepLayer.isHDR(image)
        func context(_ width: Int, _ height: Int) throws -> CGContext {
            deep ? try DeepLayer.context(width: width, height: height, hdr: hdr)
                 : try BrushRaster.context(width: width, height: height, mask: mask)
        }
        let source = limit == nil ? image : DownsampleCache.shared.image(image, drawnAt: max(CGFloat(w) / CGFloat(image.width), CGFloat(h) / CGFloat(image.height)))
        let input = try context(source.width, source.height)
        BrushRaster.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height), mask: mask, context: input)
        let output = try context(w, h)
        guard let from = input.data, let into = output.data else { throw ExportError.render }
        var vertices: [SIMD4<Double>] = []
        for (i, point) in points.enumerated() {
            let u = Double(i % (divisions + 1)) / Double(divisions)
            let v = Double(i / (divisions + 1)) / Double(divisions)
            vertices.append(SIMD4((point.x - left) * Double(w) / size.width, (point.y - top) * Double(h) / size.height,
                                  (transform.flipX ? 1 - u : u) * Double(source.width),
                                  (transform.flipY ? 1 - v : v) * Double(source.height)))
        }
        withExtendedLifetime(input) {
            mesh_raster(from, Int32(source.width), Int32(source.height), into, Int32(w), Int32(h), vertices, Int32(divisions),
                        mask ? 1 : 4, deep, hdr, transform.sampling == .nearest)
        }
        guard let result = output.makeImage() else { throw ExportError.render }
        return (result, placed)
    }
}

extension EditorSession {
    var canStartWarp: Bool {
        guard !transformsAsGroup, !transformTargetsMask, let layer = activeLayer, layer.asset != nil,
              layer.gifAnimation == nil, layer.movie == nil else { return false }
        guard let edit = transformEdit else { return canTransform }
        return edit.layerID == layer.id && edit.floating == nil && edit.corners == nil && edit.mesh == nil
    }

    func beginWarp() {
        guard canStartWarp else { return }
        if transformEdit == nil { beginTransform() }
        guard let edit = transformEdit else { return }
        transformEdit = TransformEdit(layerID: edit.layerID, draft: edit.draft, persistent: true, mesh: WarpMesh())
    }

    /// A linked mask with its own placement first needs to be in the layer's coordinates.
    private func meshMask(_ layer: ImageLayer, limit: CGFloat?) throws -> CGImage? {
        guard var mask = layer.mask, mask.isLinked, let asset = layer.asset else { return nil }
        mask.isEnabled = true
        guard let image = mask.clipImage(placement: mask.placement, over: layer.transform,
                                        width: asset.image.width, height: asset.image.height, limit: limit)
        else { throw ExportError.render }
        return image
    }

    func meshPreview(for layer: ImageLayer) -> (image: CGImage, mask: CGImage?, transform: LayerTransform)? {
        guard let edit = transformEdit, edit.layerID == layer.id, let mesh = edit.mesh, mesh.changed,
              let image = layer.asset?.image else { return nil }
        if let cache = meshCache, cache.mesh == mesh, cache.draft == edit.draft, cache.image === image,
           cache.mask == layer.mask { return cache.result }
        let limit: CGFloat = 1280
        guard let warped = try? mesh.warp(image, transform: edit.draft, mask: false, limit: limit, deep: false) else { return nil }
        var mask: CGImage?
        if let original = layer.mask, original.isEnabled {
            if let linked = try? meshMask(layer, limit: limit) {
                mask = try? mesh.warp(linked, transform: edit.draft, mask: true, limit: limit, deep: false).image
            } else {
                mask = original.clipImage(placement: original.placement ?? layer.transform, over: warped.transform,
                                          width: warped.image.width, height: warped.image.height)
            }
        }
        var result = (warped.image, mask, warped.transform)
        if let effects = layer.effects, !effects.visible.isEmpty {
            let scale = CGFloat(warped.image.width) / warped.transform.size.width
            if let rendered = try? LayerEffectsRenderer.render(warped.image, mask: mask, effects: effects.scaled(by: scale)) {
                let grown = LayerEffectsRenderer.placed(warped.transform, image: rendered.image, inset: rendered.inset)
                result = (rendered.image, nil, grown)
            }
        }
        meshCache = MeshCache(mesh: mesh, draft: edit.draft, image: image, mask: layer.mask, result: result)
        return result
    }

    func commitWarp(_ edit: TransformEdit, mesh: WarpMesh) {
        guard let index = document?.layers.firstIndex(where: { $0.id == edit.layerID }),
              let layer = document?.layers[index], let source = layer.asset else { return }
        do {
            let deep = try DeepLayer.flattened(source)
            let full = try mesh.warp(deep ?? source.image, transform: edit.draft, mask: false, limit: nil, deep: deep != nil)
            let warped = try DistortWarp.trim(full)
            let asset = deep == nil ? ImportedImage(image: warped.image, thumbnail: try PixelAdjust.thumbnail(of: warped.image), name: layer.name)
                                    : try DeepLayer.asset(warped.image, name: layer.name)
            var mask = layer.mask
            if let linked = try meshMask(layer, limit: nil) {
                let moved = try mesh.warp(linked, transform: edit.draft, mask: true, limit: nil, deep: false).image
                if moved !== linked {
                    guard let cropped = moved.cropping(to: warped.crop) else { throw ExportError.render }
                    mask = LayerMask(asset: try LayerMask.asset(from: cropped), isEnabled: layer.mask?.isEnabled ?? true)
                }
            } else if mask?.placement == nil {
                mask?.placement = layer.transform
            }
            beginEdit("Warp Layer")
            document?.layers[index].asset = asset
            document?.layers[index].transform = warped.transform
            document?.layers[index].mask = mask
            endEdit()
        } catch { brushError = error.localizedDescription }
    }
}

struct MeshCache {
    let mesh: WarpMesh
    let draft: LayerTransform
    let image: CGImage
    let mask: LayerMask?
    let result: (image: CGImage, mask: CGImage?, transform: LayerTransform)
}
