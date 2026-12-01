import AppKit
import Testing
@testable import Compositor

struct CameraRawRenderIntegrityTests {
    @Test func numberDraftCommitsStepsAndReverts() {
        let range = CameraRawSettings.toneRange
        #expect(CameraRawNumberDraft.resolve(text: "30", current: 0, range: range, decimals: 0) == .apply(30))
        #expect(CameraRawNumberDraft.resolve(text: " 12 ", current: 0, range: range, decimals: 0) == .apply(12))
        #expect(CameraRawNumberDraft.resolve(text: "30.6", current: 0, range: range, decimals: 0) == .apply(31))
        #expect(CameraRawNumberDraft.resolve(text: "1,5", current: 0, range: range, decimals: 1) == .apply(1.5))
        #expect(CameraRawNumberDraft.resolve(text: "150", current: 0, range: range, decimals: 0) == .apply(100))
        #expect(CameraRawNumberDraft.resolve(text: "-150", current: 0, range: range, decimals: 0) == .apply(-100))
        #expect(CameraRawNumberDraft.resolve(text: "30", current: 30, range: range, decimals: 0) == .unchanged)
        #expect(CameraRawNumberDraft.resolve(text: "-", current: 4, range: range, decimals: 0) == .revert)
        #expect(CameraRawNumberDraft.resolve(text: "", current: 4, range: range, decimals: 0) == .revert)
        #expect(CameraRawNumberDraft.resolve(text: "abc", current: 4, range: range, decimals: 0) == .revert)
        #expect(CameraRawNumberDraft.resolve(text: ".", current: 4, range: range, decimals: 0) == .revert)
    }

    @Test func numericHubFlushesTheVisibleText() {
        let inputs = CameraRawNumericInputs()
        let holder = CameraRawNumberHolder()
        holder.value = 0
        holder.range = CameraRawSettings.toneRange
        holder.decimals = 0
        holder.text = "25"
        holder.onCommit = { holder.value = $0 }
        inputs.register(UUID()) { holder.flush() }
        inputs.flush()
        #expect(holder.value == 25)
        #expect(holder.text == "25")
        holder.text = "nope"
        inputs.flush()
        #expect(holder.value == 25)
        #expect(holder.text == "25")
    }

    @Test func obsoletePreviewIsNotPresented() {
        let layer = UUID()
        let current = CameraRawPreviewDecision(
            requestID: 2, latestRequestID: 2, layerID: layer, activeLayerID: layer,
            sourceRevision: 1, activeSourceRevision: 1, previewEnabled: true,
            committing: false, cancelled: false, editStillOpen: true, newerPending: false,
            gradePixelWidth: 100, gradePixelHeight: 100,
            activeGradePixelWidth: 100, activeGradePixelHeight: 100)
        #expect(current.shouldPresent)
        var older = current
        older.requestID = 1
        older.newerPending = true
        #expect(!older.shouldPresent)
        var otherLayer = current
        otherLayer.layerID = UUID()
        #expect(!otherLayer.shouldPresent)
        var disabled = current
        disabled.previewEnabled = false
        #expect(!disabled.shouldPresent)
        var cancelled = current
        cancelled.cancelled = true
        #expect(!cancelled.shouldPresent)
        var committing = current
        committing.committing = true
        #expect(!committing.shouldPresent)
        var closed = current
        closed.editStillOpen = false
        #expect(!closed.shouldPresent)
        var staleSource = current
        staleSource.sourceRevision = 0
        #expect(!staleSource.shouldPresent)
        var staleResolution = current
        staleResolution.gradePixelWidth = 50
        #expect(!staleResolution.shouldPresent)
    }

    @Test func renderTracesDoNotShareStageCounts() throws {
        let context = try DeepLayer.context(width: 8, height: 2)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        for index in 0..<16 {
            pixels[index * 4] = 20000
            pixels[index * 4 + 1] = 10000
            pixels[index * 4 + 2] = 4000
            pixels[index * 4 + 3] = 65535
        }
        let deep = try #require(context.makeImage())
        var tone = CameraRawSettings()
        tone.exposure = 0.4
        var sharp = CameraRawSettings()
        sharp.detail.sharpenAmount = 40
        let first = CameraRawRenderTrace(id: 1, purpose: .direct)
        let second = CameraRawRenderTrace(id: 2, purpose: .direct)
        camera_raw_native_stages_reset()
        _ = try tone.applyNativeSixteenBitGrade(deep, trace: first)
        _ = try sharp.applyNativeSixteenBitGrade(deep, trace: second)
        #expect(first.stages.sharpen == 0)
        #expect(first.stages.detail == 0)
        #expect(first.requested.contains(.foldedColor))
        #expect(second.stages.detail == 1)
        #expect(second.stages.sharpen == 1)
        #expect(second.requested.contains(.detail))
        #expect(first.route == "native16")
        var global = CameraRawNativeStageCounts()
        camera_raw_native_stages_read(&global)
        #expect(global.sharpen == 1)
        #expect(global.detail == 1)
        #expect(first.stages.detail + second.stages.detail == global.detail)
    }

    @Test func parallelDirectGradesKeepSeparateStageCounts() async throws {
        let context = try DeepLayer.context(width: 32, height: 16)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        for index in 0..<(32 * 16) {
            let i = index * 4
            pixels[i] = 30000
            pixels[i + 1] = 20000
            pixels[i + 2] = 10000
            pixels[i + 3] = 65535
        }
        let deep = try #require(context.makeImage())
        var tone = CameraRawSettings()
        tone.exposure = 0.3
        var dehaze = CameraRawSettings()
        dehaze.exposure = 0.2
        dehaze.dehaze = 35
        let first = CameraRawRenderTrace(id: 11, purpose: .direct)
        let second = CameraRawRenderTrace(id: 12, purpose: .direct)
        let deepCopy = try DeepLayer.image(deep)
        camera_raw_native_stages_reset()
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { _ = try tone.applyNativeSixteenBitGrade(deep, trace: first) }
            group.addTask { _ = try dehaze.applyNativeSixteenBitGrade(deepCopy, trace: second) }
            try await group.waitForAll()
        }
        #expect(first.stages.dehaze == 0)
        #expect(second.stages.dehaze == 1)
        #expect(first.stages.lookup >= 1)
        #expect(first.requested.contains(.foldedColor))
        #expect(second.requested.contains(.dehaze))
    }

    @MainActor
    @Test func olderPreviewDoesNotReplaceANewerRequest() async throws {
        await PreviewTestTurnstile.shared.acquire()
        defer { PreviewTestTurnstile.shared.release() }
        let gate = PreviewGate()
        gate.block(1)
        FilterPreviewTesting.hold = { id in await gate.enter(id) }
        defer {
            FilterPreviewTesting.hold = nil
            gate.releaseAll()
        }
        let session = EditorSession()
        session.createDocument(width: 8, height: 8)
        let image = try gray()
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Gray"))
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        await gate.waitUntilArrived(1)
        var settings = edit.settings
        settings.cameraRaw.exposure = 0.8
        session.updateFilter(settings, preview: true)
        #expect(edit.pending != nil)
        #expect(edit.settings.cameraRaw.exposure == 0.8)
        gate.release(1)
        while edit.previewTask != nil || edit.pending != nil {
            if let task = edit.previewTask { await task.value } else { await Task.yield() }
        }
        let discarded = edit.renderTraces.filter { $0.disposition == .discarded }
        let presented = edit.renderTraces.filter { $0.disposition == .presented }
        #expect(!discarded.isEmpty)
        #expect(presented.last?.settings.exposure == 0.8)
        #expect(edit.settings.cameraRaw.exposure == 0.8)
        #expect(edit.preparedIsDiagnostic == false)
        session.cancelFilter()
    }

    @MainActor
    @Test func disablingPreviewDropsTheResultAndCommitIgnoresIt() async throws {
        await PreviewTestTurnstile.shared.acquire()
        defer { PreviewTestTurnstile.shared.release() }
        let gate = PreviewGate()
        gate.block(1)
        FilterPreviewTesting.hold = { id in await gate.enter(id) }
        defer {
            FilterPreviewTesting.hold = nil
            gate.releaseAll()
        }
        let session = EditorSession()
        session.createDocument(width: 8, height: 8)
        let image = try gray()
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Gray"))
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        await gate.waitUntilArrived(1)
        session.updateFilter(edit.settings, preview: false)
        #expect(edit.preparedPreview == nil)
        gate.release(1)
        while edit.previewTask != nil { await edit.previewTask?.value }
        #expect(edit.renderTraces.contains { $0.disposition == .discarded || $0.disposition == .cancelled })
        #expect(edit.preparedPreview == nil)
        var settings = edit.settings
        settings.cameraRaw.exposure = 0.5
        session.updateFilter(settings, preview: false)
        let holder = CameraRawNumberHolder()
        holder.text = "40"
        holder.value = 0
        holder.range = CameraRawSettings.toneRange
        holder.onCommit = { value in
            var next = edit.settings
            next.cameraRaw.temperature = value
            session.updateFilter(next, preview: false)
        }
        edit.numericInputs.register(UUID()) { holder.flush() }
        await session.commitFilter()
        let trace = try #require(session.lastCameraRawCommitTrace)
        #expect(trace.purpose == .commit)
        #expect(trace.disposition == .committed)
        #expect(trace.settings.exposure == 0.5)
        #expect(trace.settings.temperature == 40)
        #expect(trace.route == "native16" || trace.route == "legacy8")
        session.undo()
        let restored = try #require(session.activeLayer?.asset?.image)
        #expect(restored.width == image.width)
        session.redo()
        #expect(session.activeLayer?.asset?.image !== image)
    }

    @MainActor
    @Test func rapidUpdatesPresentOnlyTheLatestExposure() async throws {
        await PreviewTestTurnstile.shared.acquire()
        defer { PreviewTestTurnstile.shared.release() }
        let gate = PreviewGate()
        gate.block(1)
        FilterPreviewTesting.hold = { id in await gate.enter(id) }
        defer { FilterPreviewTesting.hold = nil }
        let session = EditorSession()
        session.createDocument(width: 8, height: 8)
        session.insert(ImportedImage(image: try gray(), thumbnail: try gray(), name: "Gray"))
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        await gate.waitUntilArrived(1)
        for exposure in [0.2, 0.5, 0.9] {
            var settings = edit.settings
            settings.cameraRaw.exposure = exposure
            session.updateFilter(settings, preview: true)
        }
        #expect(edit.pending?.requestID == 4)
        #expect(edit.pending?.settings.cameraRaw.exposure == 0.9)
        #expect(edit.previewTask != nil)
        gate.release(1)
        while edit.previewTask != nil || edit.pending != nil {
            if let task = edit.previewTask { await task.value } else { await Task.yield() }
        }
        let presented = edit.renderTraces.filter { $0.disposition == .presented }
        #expect(presented.last?.settings.exposure == 0.9)
        #expect(edit.renderTraces.contains { $0.disposition == .discarded })
        #expect(edit.settings.cameraRaw.exposure == 0.9)
        session.cancelFilter()
    }

    @MainActor
    @Test func cancelDuringPreviewDoesNotPresentLater() async throws {
        await PreviewTestTurnstile.shared.acquire()
        defer { PreviewTestTurnstile.shared.release() }
        let gate = PreviewGate()
        gate.block(1)
        FilterPreviewTesting.hold = { id in await gate.enter(id) }
        FilterPreviewTesting.didSettle = { gate.settle($0) }
        defer {
            FilterPreviewTesting.hold = nil
            FilterPreviewTesting.didSettle = nil
        }
        let session = EditorSession()
        session.createDocument(width: 8, height: 8)
        let image = try gray()
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Gray"))
        session.beginFilter(.cameraRaw)
        await gate.waitUntilArrived(1)
        session.cancelFilter()
        #expect(session.filterEdit == nil)
        gate.release(1)
        await gate.waitUntilSettled(1)
        await Task.yield()
        #expect(session.filterEdit == nil)
        #expect(session.activeLayer?.asset?.image === image)
    }

    @MainActor
    @Test func okDuringPreviewCommitsTheSnapshot() async throws {
        await PreviewTestTurnstile.shared.acquire()
        defer { PreviewTestTurnstile.shared.release() }
        let gate = PreviewGate()
        gate.block(1)
        FilterPreviewTesting.hold = { id in await gate.enter(id) }
        FilterPreviewTesting.didSettle = { gate.settle($0) }
        defer {
            FilterPreviewTesting.hold = nil
            FilterPreviewTesting.didSettle = nil
        }
        let session = EditorSession()
        session.createDocument(width: 8, height: 8)
        let image = try gray()
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Gray"))
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        await gate.waitUntilArrived(1)
        var settings = edit.settings
        settings.cameraRaw.exposure = 0.7
        session.updateFilter(settings, preview: true)
        await session.commitFilter()
        let committed = try #require(session.activeLayer?.asset?.image)
        let trace = try #require(session.lastCameraRawCommitTrace)
        #expect(trace.purpose == .commit)
        #expect(trace.disposition == .committed)
        #expect(trace.settings.exposure == 0.7)
        #expect(session.filterEdit == nil)
        gate.release(1)
        await gate.waitUntilSettled(1)
        await Task.yield()
        #expect(session.filterEdit == nil)
        #expect(session.activeLayer?.asset?.image === committed)
        session.undo()
        #expect(session.activeLayer?.asset?.image === image)
        session.redo()
        #expect(session.activeLayer?.asset?.image === committed)
    }

    @MainActor
    @Test func sharpenMaskDoesNotRemainThePresentedPhotograph() async throws {
        await PreviewTestTurnstile.shared.acquire()
        defer { PreviewTestTurnstile.shared.release() }
        let gate = PreviewGate()
        gate.block(1)
        gate.block(2)
        FilterPreviewTesting.hold = { id in await gate.enter(id) }
        defer {
            FilterPreviewTesting.hold = nil
            gate.releaseAll()
        }
        let session = EditorSession()
        session.createDocument(width: 8, height: 8)
        session.insert(ImportedImage(image: try gray(), thumbnail: try gray(), name: "Gray"))
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        await gate.waitUntilArrived(1)
        edit.cameraRawSharpenMask = true
        var settings = edit.settings
        settings.cameraRaw.detail.sharpenAmount = 30
        session.updateFilter(settings, preview: true)
        #expect(edit.pending?.diagnosticOverlay == true)
        gate.release(1)
        await gate.waitUntilArrived(2)
        edit.cameraRawSharpenMask = false
        session.updateFilter(edit.settings, preview: true)
        #expect(edit.pending?.diagnosticOverlay == false)
        gate.release(2)
        while edit.previewTask != nil || edit.pending != nil {
            if let task = edit.previewTask { await task.value } else { await Task.yield() }
        }
        #expect(edit.renderTraces.contains { $0.diagnosticOverlay && $0.disposition == .discarded })
        #expect(edit.renderTraces.last { $0.disposition == .presented }?.diagnosticOverlay == false)
        #expect(edit.preparedIsDiagnostic == false)
        session.cancelFilter()
    }

    private func gray() throws -> CGImage {
        let context = try BrushRaster.context(width: 8, height: 8, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        return try #require(context.makeImage())
    }
}

/// The preview hold is process-global, so the session tests take turns.
final class PreviewTestTurnstile: @unchecked Sendable {
    static let shared = PreviewTestTurnstile()
    private let lock = NSLock()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if !busy {
                busy = true
                lock.unlock()
                continuation.resume()
                return
            }
            waiters.append(continuation)
            lock.unlock()
        }
    }

    func release() {
        lock.lock()
        if let next = waiters.first {
            waiters.removeFirst()
            lock.unlock()
            next.resume()
            return
        }
        busy = false
        lock.unlock()
    }
}

final class PreviewGate: @unchecked Sendable {
    private let lock = NSLock()
    private var blocked = Set<UInt64>()
    private var waiting: [UInt64: CheckedContinuation<Void, Never>] = [:]
    private var arrived: [UInt64] = []
    private var settled: [UInt64] = []
    private var arrivalWaiters: [(UInt64, CheckedContinuation<Void, Never>)] = []
    private var settleWaiters: [(UInt64, CheckedContinuation<Void, Never>)] = []

    func settle(_ id: UInt64) {
        lock.lock()
        settled.append(id)
        let ready = settleWaiters.filter { $0.0 == id }.map(\.1)
        settleWaiters.removeAll { $0.0 == id }
        lock.unlock()
        for waiter in ready { waiter.resume() }
    }

    func waitUntilSettled(_ id: UInt64) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if settled.contains(id) {
                lock.unlock()
                continuation.resume()
                return
            }
            settleWaiters.append((id, continuation))
            lock.unlock()
        }
    }

    func block(_ id: UInt64) {
        lock.lock()
        blocked.insert(id)
        lock.unlock()
    }

    func enter(_ id: UInt64) async {
        lock.lock()
        arrived.append(id)
        let ready = arrivalWaiters.filter { $0.0 == id }.map(\.1)
        arrivalWaiters.removeAll { $0.0 == id }
        let shouldWait = blocked.contains(id)
        lock.unlock()
        for waiter in ready { waiter.resume() }
        guard shouldWait else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if !blocked.contains(id) {
                lock.unlock()
                continuation.resume()
                return
            }
            waiting[id] = continuation
            lock.unlock()
        }
    }

    func release(_ id: UInt64) {
        lock.lock()
        blocked.remove(id)
        let continuation = waiting.removeValue(forKey: id)
        lock.unlock()
        continuation?.resume()
    }

    func releaseAll() {
        lock.lock()
        blocked.removeAll()
        let pending = waiting
        waiting.removeAll()
        let arrivals = arrivalWaiters
        arrivalWaiters.removeAll()
        let settlers = settleWaiters
        settleWaiters.removeAll()
        lock.unlock()
        for continuation in pending.values { continuation.resume() }
        for pair in arrivals { pair.1.resume() }
        for pair in settlers { pair.1.resume() }
    }

    func waitUntilArrived(_ id: UInt64) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if arrived.contains(id) {
                lock.unlock()
                continuation.resume()
                return
            }
            arrivalWaiters.append((id, continuation))
            lock.unlock()
        }
    }
}
