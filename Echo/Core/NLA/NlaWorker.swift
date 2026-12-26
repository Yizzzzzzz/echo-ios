import Foundation

/// 独立串行队列执行同步解码和推理。保留原 Swift Task，内层取消检查仍然有效。
private final class NlaExecutor: SerialExecutor {
    private let queue = DispatchQueue(label: "com.kangkang.echo.nla", qos: .utility)

    func enqueue(_ job: UnownedJob) {
        queue.async { job.runSynchronously(on: self.asUnownedSerialExecutor()) }
    }
}

actor NlaWorker {
    static let shared = NlaWorker()
    private let executor = NlaExecutor()
    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    func run<T: Sendable>(_ work: @Sendable () throws -> T) throws -> T {
        try Task.checkCancellation()
        return try work()
    }
}
