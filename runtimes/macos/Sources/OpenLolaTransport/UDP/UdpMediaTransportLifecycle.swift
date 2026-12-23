import OpenLolaEvidenceModels
import OpenLolaSessionDomain
import OpenLolaContracts
// Implements UdpMediaTransportLifecycle media transport boundary, separating packet I/O from session policy.
import Darwin
import os

extension UdpMediaTransport {
    public func close() {
        guard markClosedForCleanup() else {
            return
        }
        interruptBlockingReceive()
        closeUdpSocket(descriptor)
    }

    func withOpenSocketLock<R>(_ operation: () throws -> R) throws -> R {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isClosed else {
            throw UdpPcmRouteProbeError.receiveFailed(EBADF)
        }
        return try operation()
    }

    package func openSocketDescriptor() throws -> Int32 {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isClosed else {
            throw UdpPcmRouteProbeError.receiveFailed(EBADF)
        }
        return descriptor
    }

    package func requireSocketOpenAfterBlockingOperation() throws {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isClosed else {
            throw UdpPcmRouteProbeError.receiveFailed(EBADF)
        }
    }

    private func markClosedForCleanup() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isClosed else {
            return false
        }
        isClosed = true
        return true
    }

    private func interruptBlockingReceive() {
        let result = shutdown(descriptor, SHUT_RDWR)
        guard result != 0 else {
            return
        }
        let savedErrno = errno
        if savedErrno == EBADF || savedErrno == EINVAL || savedErrno == ENOTCONN || savedErrno == ENOTSOCK {
            return
        }
        os_log(
            .error,
            "shutdown failed while interrupting UDP receive on socket %{public}d with errno %{public}d",
            descriptor,
            savedErrno
        )
    }
}

extension UdpMediaTransport {
    /// True when a datagram of the connected peer is waiting; it stays in the queue.
    package func hasDatagramFromConnectedPeer() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isClosed else {
            return false
        }
        var peer = sockaddr_in()
        var source = sockaddr_in()
        var peerLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        var sourceLength = peerLength
        var byte: UInt8 = 0
        let connected = withUnsafeMutablePointer(to: &peer) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(descriptor, $0, &peerLength) }
        }
        guard connected == 0 else {
            return false
        }
        let received = withUnsafeMutablePointer(to: &source) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                recvfrom(descriptor, &byte, 1, MSG_PEEK | MSG_DONTWAIT, $0, &sourceLength)
            }
        }
        return received > 0 && source.sin_addr.s_addr == peer.sin_addr.s_addr && source.sin_port == peer.sin_port
    }
}
