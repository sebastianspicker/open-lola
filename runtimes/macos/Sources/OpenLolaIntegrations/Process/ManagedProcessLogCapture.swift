// Copies the output of a child process into its log file, keeping a long log's beginning and end with bounded memory.
import Darwin
import Dispatch
import Foundation

/// A log longer than twice this keeps this many bytes from its start and from its end.
private let managedProcessLogEndByteLimit = 524_288

final class ManagedProcessLogCapture: @unchecked Sendable {
    let pipe = Pipe()
    private let logHandle: FileHandle
    private let endLimit: Int
    /// The file may already hold the log of an earlier run, which stays.
    private let startOffset: off_t
    /// Every read, write and close runs here, so that nothing is dropped or written to a closed handle.
    private let queue = DispatchQueue(label: "open-lola.managed-process.log")
    private var chunk = [UInt8](repeating: 0, count: 64 * 1_024)
    /// Bytes from the start that stay if the log has to be cut.
    private var headCount = 0
    private var totalCount = 0
    private var tail = Data()
    private var tailWritten = false
    private var writeFailed = false
    private var closed = false

    init(logHandle: FileHandle, endLimit: Int = managedProcessLogEndByteLimit) {
        self.logHandle = logHandle
        self.endLimit = endLimit
        startOffset = lseek(logHandle.fileDescriptor, 0, SEEK_END)
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard let self else {
                // Nobody keeps the log any more: go on draining, and stop at end of file.
                if handle.availableData.isEmpty { handle.readabilityHandler = nil }
                return
            }
            self.queue.sync { self.readAvailable(from: handle) }
        }
    }

    func close() throws {
        try queue.sync {
            guard !closed else { return }
            closed = true
            let readHandle = pipe.fileHandleForReading
            readHandle.readabilityHandler = nil
            // Closing our write end first lets EOF arrive. The descriptor stays blocking, so poll before
            // each read to survive a grandchild holding the pipe.
            try? pipe.fileHandleForWriting.close()
            let deadline = DispatchTime.now().uptimeNanoseconds + 1_000_000_000
            while DispatchTime.now().uptimeNanoseconds < deadline,
                  readChunk(readHandle.fileDescriptor, timeoutMilliseconds: 200) == .data {}
            writeTail()
            try readHandle.close()
            try logHandle.close()
        }
    }

    private func readAvailable(from handle: FileHandle) {
        guard !closed, readChunk(handle.fileDescriptor, timeoutMilliseconds: 0) == .end else { return }
        // At end of file the handler would be called again and again.
        handle.readabilityHandler = nil
        writeTail()
    }

    private enum ReadResult {
        case data
        case nothing
        /// End of file, or an error that no later read can recover from.
        case end
    }

    private func readChunk(_ descriptor: Int32, timeoutMilliseconds: Int32) -> ReadResult {
        var pollDescriptor = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        let ready = poll(&pollDescriptor, 1, timeoutMilliseconds)
        if ready == 0 || (ready < 0 && errno == EINTR) { return .nothing }
        guard ready > 0 else { return .end }
        let count = read(descriptor, &chunk, chunk.count)
        if count < 0 && (errno == EINTR || errno == EAGAIN) { return .nothing }
        guard count > 0 else { return .end }
        consume(Data(chunk[0..<count]))
        return .data
    }

    private func consume(_ data: Data) {
        // Written at once up to the limit, so that a crash of this program loses as little as possible.
        write(data.prefix(max(0, 2 * endLimit - totalCount)))
        let headIsOpen = headCount == totalCount
        totalCount += data.count
        var headBytes = headIsOpen ? min(data.count, max(0, endLimit - headCount)) : 0
        // A cut inside a UTF-8 character leaves its remaining bytes with the beginning.
        while headIsOpen, headBytes < data.count, (endLimit..<(endLimit + 3)).contains(headCount + headBytes),
              isUtf8Continuation(data[data.startIndex + headBytes]) {
            headBytes += 1
        }
        headCount += headBytes
        tail.append(data.dropFirst(headBytes))
        if tail.count > 2 * endLimit {
            tail = Data(tail.suffix(endLimit))
        }
    }

    private func writeTail() {
        guard !tailWritten else { return }
        tailWritten = true
        defer { tail = Data() }
        guard totalCount > 2 * endLimit, !writeFailed else { return }
        var kept = tail.suffix(endLimit)
        for _ in 0..<3 where kept.first.map(isUtf8Continuation) == true {
            kept = kept.dropFirst()
        }
        // The file is open for appending, so what follows lands behind the cut.
        let wasCut = startOffset >= 0
            && ftruncate(logHandle.fileDescriptor, startOffset + off_t(headCount)) == 0
        let leftOut = totalCount - (wasCut ? headCount : 2 * endLimit) - kept.count
        write(Data("\n[log truncated: \(max(0, leftOut)) bytes left out]\n".utf8))
        write(kept)
    }

    private func isUtf8Continuation(_ byte: UInt8) -> Bool {
        byte & 0b1100_0000 == 0b1000_0000
    }

    private func write(_ data: Data) {
        guard !writeFailed, !data.isEmpty else { return }
        do {
            try logHandle.write(contentsOf: data)
        } catch {
            // Keep draining the pipe even if the optional log cannot be written.
            writeFailed = true
        }
    }
}
