import Foundation

/// Optional persisted Depth Focus map for a `cameraRawFull` correction node.
nonisolated struct LayerCorrectionDepthSidecarPersistentState: Codable, Equatable, Sendable {
    var modelRevision: String
    var width: Int
    var height: Int
    var values: [Float]
    /// Stack source dimensions when saved; older sidecars omit these keys.
    var sourceWidth: Int?
    var sourceHeight: Int?

    init(map: DepthMap, modelRevision: String, sourceWidth: Int? = nil, sourceHeight: Int? = nil) {
        self.modelRevision = modelRevision
        width = map.width
        height = map.height
        values = map.values
        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
    }

    func makeMap(expectedSourceWidth: Int? = nil, expectedSourceHeight: Int? = nil) -> DepthMap? {
        guard width > 0, height > 0, values.count == width * height else { return nil }
        guard values.allSatisfy(\.isFinite) else { return nil }
        if let savedW = sourceWidth, let savedH = sourceHeight,
           let expectedW = expectedSourceWidth, let expectedH = expectedSourceHeight,
           savedW != expectedW || savedH != expectedH {
            return nil
        }
        return DepthMap(values: values, width: width, height: height)
    }
}