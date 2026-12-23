// Captures process-pipe bytes under a hard limit and records truncation so child output cannot grow memory without bound.
import Foundation

package final class BoundedPipeCapture: @unchecked Sendable {
    package enum LimitMode {
        case bytes
        case characters
    }

    private let readHandle: FileHandle
    private let writeHandle: FileHandle
    private let limit: Int
    private let mode: LimitMode
    private let lock = NSLock()
    /// Held from reading a chunk until it is captured, and while the handle is drained and closed.
    private let readLock = NSLock()
    private var prefixData = Data()
    private var didFinish = false
    private var failure: String?
    private static let maxConsecutiveRetries = 1_000

    package init(pipe: Pipe, limit: Int = 65_536, mode: LimitMode = .bytes) {
        self.readHandle = pipe.fileHandleForReading
        self.writeHandle = pipe.fileHandleForWriting
        self.limit = limit
        self.mode = mode
        readHandle.readabilityHandler = { [weak self] handle in
            guard let self else {
                Self.consume(handle)  // keeps the child from blocking on a full pipe
                return
            }
            self.readLock.lock()
            defer { self.readLock.unlock() }
            if !self.isFinished {
                self.capture(Self.consume(handle))
            }
        }
    }

    @discardableResult
    private static func consume(_ handle: FileHandle) -> Data {
        let data = handle.availableData
        if data.isEmpty {
            handle.readabilityHandler = nil  // EOF: stop the handler spinning on empty reads
        }
        return data
    }

    private var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return didFinish
    }

    package func closeWriteHandle() {
        try? writeHandle.close()
    }

    /// Why draining stopped before end of stream, or nil when the whole stream was read; `prefix()` also notes it.
    package var readError: String? {
        lock.lock()
        defer { lock.unlock() }
        return failure
    }

    /// With a `drainDeadline`, draining gives up then even though a writer still holds the pipe open.
    package func prefix(drainToEnd: Bool = true, drainDeadline: DispatchTime? = nil) -> String {
        finish(drainToEnd: drainToEnd, deadline: drainDeadline)
        return captured()
    }

    /// What has been captured so far; capturing goes on.
    package func captured() -> String {
        lock.lock()
        let data = prefixData
        let readFailure = failure
        lock.unlock()
        // Evidence text: a lossy decode keeps the output instead of dropping it on one bad byte.
        // swiftlint:disable:next optional_data_string_conversion
        let text = String(decoding: data, as: UTF8.self)
        let bounded = mode == .characters ? String(text.prefix(limit)) : text
        guard let readFailure else {
            return bounded
        }
        return bounded + "\n[output capture stopped early: \(readFailure)]"
    }

    private func finish(drainToEnd: Bool, deadline: DispatchTime?) {
        let shouldDrain: Bool
        lock.lock()
        if didFinish {
            shouldDrain = false
        } else {
            didFinish = true
            shouldDrain = true
        }
        lock.unlock()

        guard shouldDrain else {
            return
        }
        readHandle.readabilityHandler = nil
        // Waits for a handler call that already runs; a later one sees that the capture is finished.
        readLock.lock()
        defer { readLock.unlock() }
        if drainToEnd, let deadline {
            drain(until: deadline)
        } else if drainToEnd {
            drain { try readHandle.read(upToCount: 64 * 1024) ?? Data() }
        }
        try? readHandle.close()
    }

    /// Reads what is there and waits for more until `deadline`; a few chunks that are already waiting are
    /// still read after it, so that a capture drained later loses nothing.
    private func drain(until deadline: DispatchTime) {
        var lateChunks = 16
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while lateChunks > 0 {
            let now = DispatchTime.now().uptimeNanoseconds
            let remaining = deadline.uptimeNanoseconds > now ? deadline.uptimeNanoseconds - now : 0
            if remaining == 0 { lateChunks -= 1 }
            var descriptor = pollfd(fd: readHandle.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, Int32(min(remaining / 1_000_000, UInt64(Int32.max))))
            if ready == -1, errno == EINTR { continue }
            guard ready > 0 else { break }
            let count = read(readHandle.fileDescriptor, &buffer, buffer.count)
            if count == 0 { return }
            guard count > 0 else {
                if errno == EINTR || errno == EAGAIN { continue }
                recordFailure("errno \(errno)")
                return
            }
            capture(Data(buffer[0..<count]))
        }
        recordFailure("the pipe was still open after the children had ended")
    }

    /// Reads until an empty chunk, retrying EINTR and EAGAIN; any other error is recorded in `readError`.
    func drain(retryDelay: TimeInterval = 0.002, read: () throws -> Data) {
        var consecutiveRetries = 0
        while true {
            do {
                let data = try read()
                if data.isEmpty {
                    return
                }
                consecutiveRetries = 0
                capture(data)
            } catch {
                let code = Self.posixErrorCode(error)
                consecutiveRetries += 1
                guard code == EINTR || code == EAGAIN, consecutiveRetries <= Self.maxConsecutiveRetries else {
                    recordFailure("\(error.localizedDescription) (\(code.map { "errno \($0)" } ?? "unknown errno"))")
                    return
                }
                if code == EAGAIN {
                    Thread.sleep(forTimeInterval: retryDelay)
                }
            }
        }
    }

    private func recordFailure(_ message: String) {
        lock.lock()
        failure = message
        lock.unlock()
    }

    private static func posixErrorCode(_ error: Error) -> Int32? {
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain {
            return Int32(nsError.code)
        }
        guard let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError,
              underlying.domain == NSPOSIXErrorDomain else {
            return nil
        }
        return Int32(underlying.code)
    }

    private func capture(_ data: Data) {
        guard !data.isEmpty else {
            return
        }
        lock.lock()
        let remaining = limit - prefixData.count
        if remaining > 0 {
            prefixData.append(contentsOf: data.prefix(remaining))
        }
        lock.unlock()
    }
}
