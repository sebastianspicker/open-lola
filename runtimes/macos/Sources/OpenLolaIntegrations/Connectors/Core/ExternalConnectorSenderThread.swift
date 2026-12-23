// Runs connector senders on threads of their own and closes their way out once their session is over.
import Dispatch
import Foundation
import OpenLolaTransport

/// macOS now and then refuses a send that may not wait although the way is free a moment later. A sender with a
/// thread of its own tries again for about a millisecond, because a lost block is heard and a lost packet costs
/// the whole picture. `attempt` must not wait itself.
func sendRetryingRefusal(
    pause: () -> Void = { usleep(200) },
    _ attempt: () throws -> UdpDatagramSendResult
) rethrows -> UdpDatagramSendResult {
    for _ in 0..<5 {
        let result = try attempt()
        guard result == .wouldBlock else { return result }
        pause()
    }
    return try attempt()
}

/// What the caller of a sender thread may hand to it: nothing else uses it while the thread does.
struct ExternalConnectorThreadTransfer<Value>: @unchecked Sendable {
    let value: Value
}

/// The way of one sender thread to its caller's `emit`; once closed, nothing passes.
/// `lock` is held while a datagram is emitted: callers share one only where `emit` is not safe for two threads.
final class ExternalConnectorDatagramGate<Datagram>: @unchecked Sendable {
    private let lock: NSLock
    private var emit: ((Datagram) throws -> Void)?

    init(lock: NSLock = NSLock(), emit: @escaping (Datagram) throws -> Void) {
        self.lock = lock
        self.emit = emit
    }

    func send(_ datagram: Datagram) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let emit else { throw ExternalConnectorSessionStopped() }
        try emit(datagram)
    }

    func close() {
        lock.lock()
        emit = nil
        lock.unlock()
    }
}

/// A thread that runs one sender and keeps what it threw.
final class ExternalConnectorSenderThread: @unchecked Sendable {
    private let lock = NSLock()
    private let group = DispatchGroup()
    private var body: (@Sendable () throws -> Void)?
    private var storedError: Error?

    /// The thread ends with the sender, so that no borrowed thread keeps its priority.
    init(name: String, qualityOfService: QualityOfService, body: @escaping @Sendable () throws -> Void) {
        self.body = body
        group.enter()
        let thread = Thread { self.run() }
        thread.qualityOfService = qualityOfService
        thread.name = name
        thread.start()
    }

    var error: Error? {
        lock.lock()
        defer { lock.unlock() }
        return storedError
    }

    /// False while the sender is still running after `timeout`.
    func wait(timeout: DispatchTime = .distantFuture) -> Bool {
        group.wait(timeout: timeout) == .success
    }

    private func run() {
        do {
            // The sender and all it holds is released before a waiting caller goes on.
            let sender = takeBody()
            try sender?()
        } catch {
            lock.lock()
            storedError = error
            lock.unlock()
        }
        group.leave()
    }

    private func takeBody() -> (@Sendable () throws -> Void)? {
        lock.lock()
        defer {
            body = nil
            lock.unlock()
        }
        return body
    }
}

/// Runs `body` on a thread at the priority of audio work, waits for it and hands its error on.
func runOnExternalConnectorAudioThread(name: String, _ body: () throws -> Void) throws {
    try withoutActuallyEscaping(body) { body in
        // The gate gives up `body` before this function returns, also when the thread object lives on.
        let gate = ExternalConnectorDatagramGate<Void>(emit: { _ in try body() })
        defer { gate.close() }
        let thread = ExternalConnectorSenderThread(name: name, qualityOfService: .userInteractive) {
            try gate.send(())
        }
        _ = thread.wait()
        if let error = thread.error { throw error }
    }
}
