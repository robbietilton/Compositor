import Foundation

/// The same work on each of several images at once: encoding, decoding or packing a project's layers, which takes one
/// core a layer at a time and is most of what saving and opening spend.
nonisolated enum ParallelWork {
    /// `body` for every item, a few at a time, its results in the items' order. The first item that fails, in that order
    /// among those reached, is the error thrown, and nothing further is started.
    /// `pixels` is the largest item's size: the larger, the fewer at once, as each holds copies of its pixels on the way.
    /// `cancels`: stops when the task is canceled, for work whose result is then not wanted. Never a save.
    static func map<Item, Result>(_ items: [Item], pixels: Int, cancels: Bool = false, _ body: (Item) throws -> Result) throws -> [Result] {
        if cancels { try Task.checkCancellation() }
        let width = min(items.count, limit(pixels: pixels))
        guard width > 1 else {
            return try items.map { item in
                if cancels { try Task.checkCancellation() }
                return try autoreleasepool { try body(item) }
            }
        }
        let state = State<Result>(count: items.count)
        DispatchQueue.concurrentPerform(iterations: width) { _ in
            while let index = state.next() {
                // The thread that asked is one of these, and the only one that knows of its task.
                if cancels, Task.isCancelled { state.stop(); return }
                state.finish(index, Swift.Result { try autoreleasepool { try body(items[index]) } })
            }
        }
        if cancels { try Task.checkCancellation() }
        return try state.results()
    }

    /// How many images of `pixels` to work on at once: one a core, while their copies (about eight bytes a pixel) stay
    /// within an eighth of the memory there is.
    static func limit(pixels: Int, memory: UInt64 = ProcessInfo.processInfo.physicalMemory,
                      cores: Int = ProcessInfo.processInfo.activeProcessorCount) -> Int {
        max(1, min(cores, Int(memory / 8) / (max(1, pixels) * 8)))
    }

    private final class State<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var upcoming = 0
        private var stopped = false
        private var finished: [Swift.Result<Value, Error>?]

        init(count: Int) { finished = Array(repeating: nil, count: count) }

        func next() -> Int? {
            lock.withLock {
                guard !stopped, upcoming < finished.count else { return nil }
                defer { upcoming += 1 }
                return upcoming
            }
        }
        func stop() { lock.withLock { stopped = true } }
        func finish(_ index: Int, _ result: Swift.Result<Value, Error>) {
            lock.withLock {
                finished[index] = result
                if case .failure = result { stopped = true }
            }
        }
        /// Items are started in order, so any not reached comes after the one that failed.
        func results() throws -> [Value] {
            try finished.map { result in
                guard let result else { throw CancellationError() }
                return try result.get()
            }
        }
    }
}
