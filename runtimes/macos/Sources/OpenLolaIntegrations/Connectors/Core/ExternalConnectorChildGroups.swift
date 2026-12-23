// Records the child process groups this program started and has not reaped, the only groups it signals.
import Darwin
import Foundation

/// A group stays listed until its leader is reaped. Until then the system cannot give its ID to another
/// process, so a signal sent from here never reaches a process this program did not start.
final class ExternalConnectorChildGroups: @unchecked Sendable {
    static let shared = ExternalConnectorChildGroups()

    private let lock = NSLock()
    private var leaders: Set<pid_t> = []

    /// Starts a child that leads its own group. The lock covers the start, so `killAll` misses no child.
    func start(_ spawn: () throws -> pid_t) rethrows -> pid_t {
        lock.lock()
        defer { lock.unlock() }
        let leader = try spawn()
        leaders.insert(leader)
        return leader
    }

    /// Signals the group of `leader`. Returns the errno of a failure, `ESRCH` for a group that is not listed.
    @discardableResult
    func signal(_ leader: pid_t, _ number: Int32) -> Int32? {
        lock.lock()
        defer { lock.unlock() }
        return unlockedSignal(leader, number)
    }

    /// Reaps `leader` if it has exited, and unlists it once there is nothing left to wait for.
    func reap(_ leader: pid_t) -> (result: pid_t, status: Int32, error: Int32) {
        lock.lock()
        defer { lock.unlock() }
        var status: Int32 = 0
        let result = waitpid(leader, &status, WNOHANG)
        let error = errno
        if result == leader || (result == -1 && error == ECHILD) {
            leaders.remove(leader)
        }
        return (result, status, error)
    }

    func killAll() {
        lock.lock()
        defer { lock.unlock() }
        for leader in leaders {
            _ = unlockedSignal(leader, SIGKILL)
        }
    }

    private func unlockedSignal(_ leader: pid_t, _ number: Int32) -> Int32? {
        // 0 and -1 mean far more than one group to kill(2), and 1 is launchd.
        guard leader > 1, leaders.contains(leader) else { return ESRCH }
        return kill(-leader, number) == 0 ? nil : errno
    }
}

public extension LoLaSessionCancellation {
    /// Observer for the stop monitor of a connector command: the first SIGINT or SIGTERM ends the session,
    /// a second one ends the child process groups and the program at once. `exit` is injectable for tests.
    func signalObserver(
        exit: @escaping @Sendable (Int32) -> Void = { _exit($0) }
    ) -> ManagedProcessStopMonitor.SignalObserver {
        { [self] number, isRepeat in
            guard !isRepeat else {
                ExternalConnectorChildGroups.shared.killAll()
                exit(128 + number)
                return
            }
            cancel(reason: externalConnectorOperatorStopReason)
            let name = ManagedProcessStopMonitor.name(for: number)
            fputs("\(name) received; stopping the session and writing the report\n", stderr)
        }
    }
}
