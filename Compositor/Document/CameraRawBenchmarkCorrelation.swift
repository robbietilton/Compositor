import Foundation

/// Benchmark-only bookkeeping so `drawable_present_ms` can name the Camera Raw request that last installed a preview.
nonisolated enum CameraRawBenchmarkCorrelation {
    static var enabled: Bool {
        ProcessInfo.processInfo.environment["CAMERA_RAW_BENCHMARK"] == "1"
            || ProcessInfo.processInfo.environment["TEST_RUNNER_CAMERA_RAW_BENCHMARK"] == "1"
    }

    private static let lock = NSLock()
    private static var pendingRequestID: UInt64 = 0
    private static var previewInstalledAt: CFAbsoluteTime = 0

    static func notePreviewPresented(requestID: UInt64) {
        guard enabled else { return }
        lock.lock()
        pendingRequestID = requestID
        previewInstalledAt = CFAbsoluteTimeGetCurrent()
        lock.unlock()
    }

    /// Consumes the pending request when a drawable present starts. `worker_to_present_ms` is from preview install to present entry (not GPU queue wait inside the handler).
    static func pendingForDrawable(presentStarted: CFAbsoluteTime) -> (UInt64, Double) {
        guard enabled else { return (0, -1) }
        lock.lock()
        defer { lock.unlock() }
        let id = pendingRequestID
        let workerToPresent = previewInstalledAt > 0 ? (presentStarted - previewInstalledAt) * 1000 : -1
        pendingRequestID = 0
        previewInstalledAt = 0
        return (id, workerToPresent)
    }
}