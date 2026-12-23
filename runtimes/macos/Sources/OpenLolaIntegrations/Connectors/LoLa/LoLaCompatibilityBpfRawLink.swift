import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Opens BPF interfaces to transmit and receive LoLa Ethernet frames with bounded timing.
import Darwin
import Foundation
import OpenLolaSessionDomain

/// Defines the validated fields for LoLa BPF raw link transmitter.
public struct LoLaBpfRawLinkTransmitter: LoLaRawLinkTransmitter {
    public var interfaceName: String
    public var sequenceIntervalNanoseconds: UInt64?

    public init(interfaceName: String, sequenceIntervalNanoseconds: UInt64? = nil) {
        self.interfaceName = interfaceName
        self.sequenceIntervalNanoseconds = sequenceIntervalNanoseconds
    }

    public func transmit(_ frames: [LoLaCompatibilityMediaFrame]) throws -> [Int] {
        try transmitGenerated { emit in
            for frame in frames {
                try emit(frame)
            }
        }
    }

    public func transmitGenerated(
        _ generate: (_ emit: (LoLaCompatibilityMediaFrame) throws -> Void) throws -> Void
    ) throws -> [Int] {
        let outcome = try transmitGeneratedOutcome(generate)
        return outcome.writtenByteCountEvidence
    }

    public func transmitGeneratedOutcome(
        _ generate: (_ emit: (LoLaCompatibilityMediaFrame) throws -> Void) throws -> Void
    ) throws -> LoLaRawLinkTransmitOutcome {
        let descriptor = try openBpfDescriptor()
        defer { close(descriptor) }
        try configureBpfDescriptor(descriptor, interfaceName: interfaceName)
        try configureNonBlockingRawLinkDescriptor(descriptor)
        let state = LoLaBpfRawLinkTransmitState(
            descriptor: descriptor,
            interfaceName: interfaceName,
            sequenceIntervalNanoseconds: sequenceIntervalNanoseconds
        )
        try generate { frame in
            try state.emit(frame)
        }
        return state.outcome
    }
}

private final class LoLaBpfRawLinkTransmitState {
    private let descriptor: Int32
    private let interfaceName: String
    private let sequenceIntervalNanoseconds: UInt64?
    private var writtenFrameCount = 0
    private var writtenBytesTotal = 0
    private var droppedFrames = 0
    private var writtenByteCounts: [Int] = []
    private var lastSequence: Int?
    private var nextSequenceDeadline = DispatchTime.now()

    init(descriptor: Int32, interfaceName: String, sequenceIntervalNanoseconds: UInt64?) {
        self.descriptor = descriptor
        self.interfaceName = interfaceName
        self.sequenceIntervalNanoseconds = sequenceIntervalNanoseconds
    }

    var outcome: LoLaRawLinkTransmitOutcome {
        LoLaRawLinkTransmitOutcome(
            writtenFrameCount: writtenFrameCount,
            writtenBytesTotal: writtenBytesTotal,
            backpressureDroppedFrames: droppedFrames,
            writtenByteCountEvidence: writtenByteCounts
        )
    }

    func emit(_ frame: LoLaCompatibilityMediaFrame) throws {
        paceIfNeeded(frame)
        let written = try writeFrame(frame)
        guard written > 0 else {
            droppedFrames += 1
            return
        }
        writtenFrameCount += 1
        writtenBytesTotal += written
        if writtenByteCounts.count < loLaRawLinkMaximumRetainedEvidenceFrames {
            writtenByteCounts.append(written)
        }
    }

    private func paceIfNeeded(_ frame: LoLaCompatibilityMediaFrame) {
        defer { lastSequence = frame.sequenceNumber }
        guard let interval = sequenceIntervalNanoseconds,
              lastSequence != nil,
              lastSequence != frame.sequenceNumber else {
            return
        }
        nextSequenceDeadline = loLaRawLinkNextDeadline(
            previous: nextSequenceDeadline,
            intervalNanoseconds: interval,
            now: DispatchTime.now()
        )
        loLaUdpMediaSleepUntil(nextSequenceDeadline)
    }

    private func writeFrame(_ frame: LoLaCompatibilityMediaFrame) throws -> Int {
        try frame.encodedFrame.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else {
                throw ExternalConnectorSessionError.socketFailed("empty raw-link frame")
            }
            let written = write(descriptor, baseAddress, rawBuffer.count)
            if written < 0, loLaBpfWriteDropsFrame(errno) {
                return 0
            }
            guard written == rawBuffer.count else {
                throw ExternalConnectorSessionError.socketFailed("bpf write \(interfaceName)")
            }
            return written
        }
    }
}

private func loLaRawLinkNextDeadline(
    previous: DispatchTime,
    intervalNanoseconds: UInt64,
    now: DispatchTime
) -> DispatchTime {
    let interval = max(1, intervalNanoseconds)
    let scheduled = previous.uptimeNanoseconds.addingReportingOverflow(interval)
    let scheduledValue = scheduled.overflow ? UInt64.max : scheduled.partialValue
    if scheduledValue > now.uptimeNanoseconds {
        return DispatchTime(uptimeNanoseconds: scheduledValue)
    }
    let reanchored = now.uptimeNanoseconds.addingReportingOverflow(interval)
    return DispatchTime(uptimeNanoseconds: reanchored.overflow ? UInt64.max : reanchored.partialValue)
}

/// Defines the validated fields for LoLa BPF raw link receiver.
public struct LoLaBpfRawLinkReceiver: LoLaRawLinkReceiver {
    public var interfaceName: String
    public var timeoutSeconds: Int
    public var peerIP: String
    /// Destination ports of the media to keep; empty keeps every IPv4/UDP frame to or from the peer.
    var mediaPorts: Set<UInt16> = []

    public init(interfaceName: String, timeoutSeconds: Int = 1, peerIP: String = "0.0.0.0") {
        self.interfaceName = interfaceName
        self.timeoutSeconds = timeoutSeconds
        self.peerIP = peerIP
    }

    public func receive(maxFrames: Int) throws -> [Data] {
        try receiveCountingSkipped(maxFrames: maxFrames).frames
    }

    /// Keeps only the peer's frames; other traffic on the link is counted, not retained.
    public func receiveCountingSkipped(maxFrames: Int) throws -> (frames: [Data], skipped: Int) {
        let descriptor = try openBpfDescriptor()
        defer { close(descriptor) }
        try configureBpfDescriptor(descriptor, interfaceName: interfaceName)
        try configureNonBlockingRawLinkDescriptor(descriptor)
        var received: [Data] = []
        var skipped = 0
        var buffer = [UInt8](repeating: 0, count: try bpfBufferLength(descriptor))
        let deadline = MonotonicDeadline(seconds: TimeInterval(max(1, timeoutSeconds)))
        while received.count < maxFrames, deadline.hasTimeRemaining {
            let byteCount = read(descriptor, &buffer, buffer.count)
            if byteCount < 0 {
                if errno == EWOULDBLOCK || errno == EAGAIN {
                    _ = try waitForReadableSocket(
                        socket: descriptor,
                        timeoutMicroseconds: 50_000
                    )
                    continue
                }
                throw ExternalConnectorSessionError.socketFailed("bpf read errno \(errno)")
            }
            guard byteCount > 0 else {
                _ = try waitForReadableSocket(
                    socket: descriptor,
                    timeoutMicroseconds: 50_000
                )
                continue
            }
            let packets = try extractBpfPackets(Array(buffer.prefix(byteCount)))
            let matching = packets.filter(isWanted)
            skipped += packets.count - matching.count
            received.append(contentsOf: matching)
        }
        guard received.count >= maxFrames else {
            guard received.isEmpty else {
                throw LoLaRawLinkReceiveTimeout(frames: received, skipped: skipped)
            }
            throw ExternalConnectorSessionError.receiveTimedOut
        }
        return (Array(received.prefix(maxFrames)), skipped)
    }

    func isWanted(_ frame: Data) -> Bool {
        mediaPorts.isEmpty
            ? LoLaCompatibilityWireFrame.isIPv4UDP(frame, peer: peerIP)
            : LoLaCompatibilityWireFrame.isMedia(frame, from: peerIP, ports: mediaPorts)
    }
}

private let bpfIoctlSetInterface: UInt = 0x8020_426c
private let bpfIoctlGetBufferLength: UInt = 0x4004_4266
private let bpfIoctlSetHeaderComplete: UInt = 0x8004_4275
private let bpfIoctlImmediate: UInt = 0x8004_4270
// The timestamp in macOS `bpf_hdr` is a `timeval32`, 8 bytes, also on 64 bit.
private let bpfHeaderCapturedLengthOffset = MemoryLayout<bpf_hdr>.offset(of: \.bh_caplen) ?? 8
private let bpfHeaderLengthOffset = MemoryLayout<bpf_hdr>.offset(of: \.bh_hdrlen) ?? 16
/// Up to the end of `bh_hdrlen`; the struct's padding behind it need not be in a record.
private let bpfHeaderMinimumByteCount = bpfHeaderLengthOffset + MemoryLayout<UInt16>.size

/// A full interface queue reports ENOBUFS on macOS; like a full buffer it costs this frame only.
func loLaBpfWriteDropsFrame(_ code: Int32) -> Bool {
    code == EAGAIN || code == EWOULDBLOCK || code == ENOBUFS
}

func loLaBpfOpenError(_ code: Int32) -> ExternalConnectorSessionError {
    let hint = code == EACCES || code == EPERM
        ? "; raw access needs administrator rights (run with sudo or grant access to /dev/bpf*)"
        : ""
    return .socketFailed("open /dev/bpf* errno \(code) (\(String(cString: strerror(code))))\(hint)")
}

private func openBpfDescriptor() throws -> Int32 {
    var openError = EBUSY
    for index in 0..<256 {
        let descriptor = open("/dev/bpf\(index)", O_RDWR)
        if descriptor >= 0 {
            return descriptor
        }
        openError = errno
        if openError != EBUSY {
            break
        }
    }
    throw loLaBpfOpenError(openError)
}

private func bpfBufferLength(_ descriptor: Int32) throws -> Int {
    var bufferLength: UInt32 = 0
    guard ioctl(descriptor, bpfIoctlGetBufferLength, &bufferLength) == 0 else {
        throw ExternalConnectorSessionError.socketFailed("BIOCGBLEN errno \(errno)")
    }
    guard bufferLength > 0 else {
        throw ExternalConnectorSessionError.socketFailed("BIOCGBLEN returned empty buffer")
    }
    return Int(bufferLength)
}

private func configureBpfDescriptor(_ descriptor: Int32, interfaceName: String) throws {
    var request = ifreq()
    try copyInterfaceName(interfaceName, into: &request)
    guard ioctl(descriptor, bpfIoctlSetInterface, &request) == 0 else {
        throw ExternalConnectorSessionError.socketFailed("BIOCSETIF \(interfaceName) errno \(errno)")
    }
    var enabled: UInt32 = 1
    guard ioctl(descriptor, bpfIoctlSetHeaderComplete, &enabled) == 0 else {
        throw ExternalConnectorSessionError.socketFailed("BIOCSHDRCMPLT errno \(errno)")
    }
    guard ioctl(descriptor, bpfIoctlImmediate, &enabled) == 0 else {
        throw ExternalConnectorSessionError.socketFailed("BIOCIMMEDIATE errno \(errno)")
    }
}

private func configureNonBlockingRawLinkDescriptor(_ descriptor: Int32) throws {
    let flags = fcntl(descriptor, F_GETFL, 0)
    guard flags >= 0 else {
        throw ExternalConnectorSessionError.socketFailed("bpf fcntl get errno \(errno)")
    }
    guard fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
        throw ExternalConnectorSessionError.socketFailed("bpf fcntl nonblock errno \(errno)")
    }
}

func extractBpfPackets(_ bytes: [UInt8]) throws -> [Data] {
    var packets: [Data] = []
    var offset = 0
    // Uses the classic net/bpf.h bpf_hdr layout; bpf_xhdr is not supported here.
    while bytes.count - offset >= bpfHeaderMinimumByteCount {
        let capturedLength = Int(readLoLaRawLinkUInt32Native(
            bytes,
            offset: offset + bpfHeaderCapturedLengthOffset
        ))
        let headerLength = Int(readLoLaRawLinkUInt16Native(
            bytes,
            offset: offset + bpfHeaderLengthOffset
        ))
        // Lengths that do not fit what was read cannot be trusted, and neither can what follows them.
        let remaining = bytes.count - offset
        guard headerLength >= bpfHeaderMinimumByteCount, headerLength <= remaining,
              capturedLength <= remaining - headerLength else {
            break
        }
        if capturedLength >= LoLaCompatibilityMediaModel.wirePayloadOffset {
            let packetOffset = offset + headerLength
            packets.append(Data(bytes[packetOffset..<packetOffset + capturedLength]))
        }
        offset += bpfWordAlign(headerLength + capturedLength)
    }
    return packets
}

private func bpfWordAlign(_ value: Int) -> Int {
    let alignment = MemoryLayout<Int32>.size
    return (value + alignment - 1) & ~(alignment - 1)
}

private func readLoLaRawLinkUInt16Native(_ bytes: [UInt8], offset: Int) -> UInt16 {
    readPrevalidatedUInt16LE(bytes, offset: offset)
}

private func readLoLaRawLinkUInt32Native(_ bytes: [UInt8], offset: Int) -> UInt32 {
    readPrevalidatedUInt32LE(bytes, offset: offset)
}

private func copyInterfaceName(_ value: String, into request: inout ifreq) throws {
    let bytes = Array(value.utf8)
    guard bytes.count < Int(IFNAMSIZ) else {
        throw ExternalConnectorSessionError.socketFailed("interface name too long \(value)")
    }
    withUnsafeMutableBytes(of: &request.ifr_name) { name in
        for index in name.indices {
            name[index] = 0
        }
        for index in bytes.indices {
            name[index] = bytes[index]
        }
    }
}

/// Options a command accepts although it has no use for them, so that older scripts keep working.
let loLaRawLinkTransmitIgnoredOptions = ["--local-ip", "--timeout-seconds"]
let loLaRawLinkReceiveIgnoredOptions = [
    "--source-ip", "--source-mac", "--destination-mac", "--packets", "--sample-rate",
    "--video-width", "--video-height", "--video-bpp"
]

/// One line for each given option that the command accepts and does not use.
func loLaIgnoredOptionNotices(_ arguments: [String], ignored: [String], command: String) -> [String] {
    let given = Set(stride(from: 0, to: arguments.count, by: 2).map { arguments[$0] })
    return ignored.filter(given.contains).map { "NOTICE: \($0) has no effect in \(command)." }
}

func parseLoLaRawLinkTransmitArguments(_ arguments: [String]) throws -> [String: String] {
    let used = [
        "--interface", "--source-ip", "--peer", "--source-mac", "--destination-mac", "--output",
        "--dry-run", "--packets", "--media", "--channels", "--sample-rate", "--frames",
        "--video-width", "--video-height", "--video-bpp"
    ]
    return try parseExternalConnectorKeyValueArguments(
        arguments,
        allowed: Set(used + loLaRawLinkTransmitIgnoredOptions)
    )
}

func parseLoLaRawLinkReceiveArguments(_ arguments: [String]) throws -> [String: String] {
    // `--frames` is the old name of `--max-frames`.
    let used = [
        "--interface", "--local-ip", "--peer", "--output", "--dry-run", "--max-frames", "--frames",
        "--media", "--channels", "--timeout-seconds"
    ]
    let values = try parseExternalConnectorKeyValueArguments(
        arguments,
        allowed: Set(used + loLaRawLinkReceiveIgnoredOptions)
    )
    guard values["--max-frames"] == nil || values["--frames"] == nil else {
        throw ExternalConnectorSessionError.duplicateArgument("--frames")
    }
    return values
}
