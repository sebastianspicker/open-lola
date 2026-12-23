// Decides whose datagrams a connector receiver takes, and tallies what it refuses.

/// The first sender of valid media keeps the session; a configured peer limits who that can be. One
/// that has been silent for 10 s may be replaced, so that a peer can start again from another address.
struct ExternalConnectorSourceLock {
    static let takeoverSilenceNanoseconds: UInt64 = 10_000_000_000

    private let peer: String
    private var holder: (host: String, port: UInt16?)?
    private var lastHeardNanoseconds: UInt64 = 0
    private(set) var takeoverCount = 0

    /// `0.0.0.0` leaves the sender open.
    init(peer: String) {
        self.peer = peer
    }

    func allowsHost(_ host: String) -> Bool {
        peer == "0.0.0.0" || host == peer
    }

    /// Asked before anything is decoded. A port is given where it is part of who the sender is.
    func admits(host: String, port: UInt16?, now: UInt64) -> Bool {
        guard allowsHost(host) else { return false }
        return holder == nil || isHolder(host: host, port: port)
            || now >= lastHeardNanoseconds &+ Self.takeoverSilenceNanoseconds
    }

    func isHolder(host: String, port: UInt16?) -> Bool {
        holder.map { $0.host == host && $0.port == port } ?? false
    }

    /// For an admitted datagram that decoded as media. True when its sender replaces a silent one.
    mutating func accept(host: String, port: UInt16?, now: UInt64) -> Bool {
        let replaces = holder != nil && !isHolder(host: host, port: port)
        holder = (host, port)
        lastHeardNanoseconds = now
        if replaces, takeoverCount < Int.max { takeoverCount += 1 }
        return replaces
    }
}

/// What a receiver did not take. Only the counts and a bounded number of reasons are kept.
struct ExternalConnectorRefusals: Codable, Equatable, Sendable {
    static let maximumReasons = 16
    static let plaintextReason = "unencrypted media with encryption configured"

    private(set) var total = 0
    /// From a host or port that is not the peer's; part of `total`.
    private(set) var foreign = 0
    /// Part of `total`.
    private(set) var plaintext = 0
    private var reasons: [String: Int] = [:]

    var mostFrequentReason: String? {
        reasons.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
    }

    mutating func refuseForeign() {
        foreign = saturatingSum(foreign, 1)
        refuse("from another sender")
    }

    mutating func refusePlaintext() {
        plaintext = saturatingSum(plaintext, 1)
        refuse(Self.plaintextReason)
    }

    mutating func refuse(_ error: any Error) {
        if error as? UltraGridCompatibilityError == .unsupportedMode(UltraGridRTPPacketCodec.plaintextMode) {
            refusePlaintext()
        } else {
            refuse(String(String(describing: error).prefix(80)))
        }
    }

    mutating func refuse(_ reason: String) {
        total = saturatingSum(total, 1)
        let key = reasons[reason] != nil || reasons.count < Self.maximumReasons ? reason : "other"
        reasons[key] = saturatingSum(reasons[key] ?? 0, 1)
    }

    private func saturatingSum(_ lhs: Int, _ rhs: Int) -> Int {
        lhs > Int.max - rhs ? Int.max : lhs + rhs
    }
}
