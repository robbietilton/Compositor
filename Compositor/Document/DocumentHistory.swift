import Foundation
import CoreGraphics
import Observation

/// Value snapshots share immutable CGImages; no pixel copies for layer edits.
@Observable
final class DocumentHistory {
    struct Snapshot {
        let document: CanvasDocument?
        let activeLayerID: UUID?
        let revision: UUID
    }
    private struct Entry {
        let name: String
        let before: Snapshot
        let after: Snapshot
    }
    private var past: [Entry] = []
    private var future: [Entry] = []
    private var revision = UUID()
    private var savedRevision: UUID?
    private var pending: Snapshot?
    private var pendingName = "Edit"
    private var depth = 0
    let entryLimit: Int
    let retainedByteLimit: Int

    /// An eighth of the Mac's memory: 2 GB of 16. One Blur or Smudge stroke on a 20-megapixel RAW keeps some 230 MB, as
    /// much as every step together was once allowed, so there was never more than one to undo.
    static let defaultByteLimit = max(512 * 1024 * 1024, Int(ProcessInfo.processInfo.physicalMemory / 8))

    init(entryLimit: Int = 100, retainedByteLimit: Int = DocumentHistory.defaultByteLimit) {
        self.entryLimit = max(0, entryLimit)
        self.retainedByteLimit = max(0, retainedByteLimit)
        savedRevision = revision
    }

    var canUndo: Bool { depth == 0 && !past.isEmpty }
    var canRedo: Bool { depth == 0 && !future.isEmpty }
    var undoName: String { past.last?.name ?? "" }
    var redoName: String { future.last?.name ?? "" }
    var isModified: Bool { revision != savedRevision }
    var undoCount: Int { past.count }
    func markSaved() { savedRevision = revision }
    /// The document as it stands, for a save that captures it now and finishes later.
    var currentRevision: UUID { revision }
    /// A save of `saved` finished. Edits made while it was writing leave the document modified; undoing back to it doesn't.
    func markSaved(_ saved: UUID) { savedRevision = saved }
    func reset() {
        past.removeAll()
        future.removeAll()
        pending = nil
        depth = 0
        revision = UUID()
        savedRevision = revision
    }

    func begin(_ name: String, document: CanvasDocument?, selection: UUID?) {
        if depth == 0 {
            pending = Snapshot(document: document, activeLayerID: selection, revision: revision)
            pendingName = name
        }
        depth += 1
    }

    /// The document as it was when the edit now ending began, if this is its outermost `end`.
    var endingEditBefore: CanvasDocument? { depth == 1 ? pending?.document : nil }

    func end(document: CanvasDocument?, selection: UUID?) {
        guard depth > 0 else { return }
        depth -= 1
        guard depth == 0, let before = pending else { return }
        pending = nil
        // Selecting, navigating, and no-op edits must preserve redo history.
        guard before.document != document else { return }
        revision = UUID()
        // What starts a document (an image opened onto the welcome screen, a new canvas) is where its history
        // starts: undoing all the way back stops at it rather than closing it.
        guard before.document != nil else {
            past.removeAll()
            future.removeAll()
            return
        }
        past.append(Entry(name: pendingName, before: before,
            after: Snapshot(document: document, activeLayerID: selection, revision: revision)))
        future.removeAll()
        trim(current: document)
    }

    func undo() -> Snapshot? {
        guard canUndo, let entry = past.popLast() else { return nil }
        future.append(entry)
        revision = entry.before.revision
        trim(current: entry.before.document)
        return entry.before
    }

    func redo() -> Snapshot? {
        guard canRedo, let entry = future.popLast() else { return nil }
        past.append(entry)
        revision = entry.after.revision
        trim(current: entry.after.document)
        return entry.after
    }

    /// Counts what an asset holds that isn't in `seen` yet, and adds it there. A 16-bit layer has its 16-bit pixels too,
    /// twice the size of its 8-bit copy. A painted layer's image is only its tiles over the image it was painted on, both
    /// shared with the steps around it (`RasterSnapshot`), unless something has had it drawn out whole.
    private static func count(_ asset: ImportedImage, seen: inout Set<ObjectIdentifier>) -> Int {
        var bytes = 0
        func add(_ image: CGImage) {
            if seen.insert(ObjectIdentifier(image)).inserted { bytes += image.bytesPerRow * image.height }
        }
        add(asset.thumbnail)
        if let deep = asset.deep { add(deep) }
        guard let raster = asset.raster else { add(asset.image); return bytes }
        guard seen.insert(ObjectIdentifier(raster)).inserted else { return bytes }
        if let base = raster.base { add(base) }
        for patch in raster.patches { add(patch.image) }
        if raster.hasMaterializedPixels { bytes += asset.image.bytesPerRow * asset.image.height }
        return bytes
    }

    private static func assets(of layer: ImageLayer) -> [ImportedImage] {
        [layer.asset, layer.mask?.asset].compactMap { $0 } + Array(layer.gifAnimation?.framePixels.values ?? [:].values)
    }

    /// Bytes retained only by history, excluding images in the live document.
    func retainedBytes(current: CanvasDocument?) -> Int {
        var seen = Set<ObjectIdentifier>()
        var seenSources = Set<ObjectIdentifier>()
        for layer in current?.layers ?? [] {
            for asset in Self.assets(of: layer) { _ = Self.count(asset, seen: &seen) }
            if let source = layer.gifAnimation?.source {
                seenSources.insert(ObjectIdentifier(source))
                for frame in source.frames { seen.insert(ObjectIdentifier(frame.thumbnail)) }
            }
        }
        var bytes = 0
        for entry in past + future {
            for snapshot in [entry.before, entry.after] {
                for layer in snapshot.document?.layers ?? [] {
                    for asset in Self.assets(of: layer) { bytes += Self.count(asset, seen: &seen) }
                    if let source = layer.gifAnimation?.source {
                        if seenSources.insert(ObjectIdentifier(source)).inserted { bytes += source.data.count }
                        for frame in source.frames where seen.insert(ObjectIdentifier(frame.thumbnail)).inserted {
                            bytes += frame.thumbnail.bytesPerRow * frame.thumbnail.height
                        }
                    }
                }
            }
        }
        return bytes
    }

    private func trim(current: CanvasDocument?) {
        while past.count + future.count > entryLimit || retainedBytes(current: current) > retainedByteLimit {
            if !past.isEmpty { past.removeFirst() }
            else if !future.isEmpty { future.removeFirst() }
            else { break }
        }
    }
}
