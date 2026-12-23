import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Spawns an external connector process, captures bounded output, and records timeout and exit status.
import Darwin
import Foundation
import OpenLolaSessionDomain
import os

private let externalConnectorTerminateGraceSeconds: TimeInterval = 2
/// Longest a run waits for the end of its children's output after the last of them has ended.
private let externalConnectorOutputDrainSeconds = 1.0
let externalConnectorWaitStatusSignalMask: Int32 = 0x7f
let externalConnectorWaitStatusStoppedMarker: Int32 = 0x7f
let externalConnectorWaitStatusExitCodeShift: Int32 = 8
/// `error` of a child that a stop kept from being launched; it is not a failure.
let externalConnectorProcessNotStartedByStop = "not started: \(externalConnectorOperatorStopReason)"

struct ExternalConnectorProcessRunConfiguration: Sendable {
    var executable: String
    var arguments: [String]
    var environment: [String: String]
    var durationSeconds: Int?
    var cancellation: LoLaSessionCancellation?

    init(
        executable: String,
        arguments: [String],
        environment: [String: String] = [:],
        durationSeconds: Int? = nil,
        cancellation: LoLaSessionCancellation? = nil
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.durationSeconds = durationSeconds
        self.cancellation = cancellation
    }
}

struct RunningExternalConnectorProcess {
    var processIdentifier: pid_t
    var stdout: BoundedPipeCapture
    var stderr: BoundedPipeCapture
    private var status: Int32?
    private var statusKnown: Bool

    init(
        processIdentifier: pid_t,
        stdout: Pipe,
        stderr: Pipe
    ) {
        self.processIdentifier = processIdentifier
        self.stdout = BoundedPipeCapture(pipe: stdout, limit: 4096, mode: .characters)
        self.stderr = BoundedPipeCapture(pipe: stderr, limit: 4096, mode: .characters)
        status = nil
        statusKnown = true
    }

    /// Looks without reaping: until then the child's group can still be signalled.
    func isRunning() -> Bool {
        status == nil && statusKnown && externalConnectorHasExited(processIdentifier, wait: false) == false
    }

    var terminationStatus: Int32? {
        mutating get {
            externalConnectorExitStatus(from: waitUntilExitStatus())
        }
    }

    var waitStatusKnown: Bool {
        mutating get {
            _ = waitUntilExitStatus()
            return statusKnown
        }
    }

    /// Waits for the child to exit and reaps it; its group is not signalled any more after this.
    @discardableResult
    mutating func waitUntilExitStatus() -> Int32? {
        if let status {
            return status
        }
        while statusKnown {
            _ = externalConnectorHasExited(processIdentifier, wait: true)
            let reaped = ExternalConnectorChildGroups.shared.reap(processIdentifier)
            if reaped.result == processIdentifier {
                status = reaped.status
                return status
            }
            if reaped.result == -1, reaped.error == ECHILD {
                statusKnown = false
            }
        }
        return nil
    }
}

/// Whether the child has exited, without reaping it; nil when it is not a child of this process any more.
private func externalConnectorHasExited(_ processIdentifier: pid_t, wait: Bool) -> Bool? {
    var information = siginfo_t()
    while true {
        let options = WEXITED | WNOWAIT | (wait ? 0 : WNOHANG)
        if waitid(P_PID, id_t(processIdentifier), &information, options) == 0 {
            return information.si_pid == processIdentifier
        }
        if errno != EINTR {
            return nil
        }
    }
}

func startExternalConnectorProcess(
    _ configuration: ExternalConnectorProcessRunConfiguration
) throws -> RunningExternalConnectorProcess {
    let stdout = Pipe()
    let stderr = Pipe()
    let processIdentifier = try ExternalConnectorChildGroups.shared.start {
        try spawnExternalConnectorProcess(
            executable: configuration.executable,
            arguments: configuration.arguments,
            environment: configuration.environment,
            stdout: stdout,
            stderr: stderr
        )
    }
    return RunningExternalConnectorProcess(
        processIdentifier: processIdentifier,
        stdout: stdout,
        stderr: stderr
    )
}

func runExternalConnectorProcess(
    _ configuration: ExternalConnectorProcessRunConfiguration
) -> ExternalConnectorProcessResult {
    guard configuration.cancellation?.isCancelled != true else {
        return ExternalConnectorProcessResult(launched: false, error: externalConnectorProcessNotStartedByStop)
    }
    do {
        var running = [try startExternalConnectorProcess(configuration)]
        waitForExternalConnectorExits(
            running.map(\.processIdentifier),
            deadline: configuration.durationSeconds.map { MonotonicDeadline(seconds: TimeInterval(max(1, $0))) },
            cancellation: configuration.cancellation
        )
        return collectExternalConnectorProcessResults(&running)[0]
    } catch {
        return ExternalConnectorProcessResult(
            launched: false,
            error: String(describing: error)
        )
    }
}

/// Waits until every child has exited, `deadline` passes or the session is stopped. `exited` is called once
/// for each child that exits while the others are waited for. No child is reaped.
func waitForExternalConnectorExits(
    _ processIdentifiers: [pid_t],
    deadline: MonotonicDeadline?,
    cancellation: LoLaSessionCancellation?,
    exited: (pid_t) -> Void = { _ in }
) {
    var waiting = processIdentifiers
    while cancellation?.isCancelled != true {
        let ended = waiting.filter { externalConnectorHasExited($0, wait: false) != false }
        waiting.removeAll(where: ended.contains)
        ended.forEach(exited)
        let remaining = deadline?.remainingSeconds ?? .greatestFiniteMagnitude
        guard !waiting.isEmpty, remaining > 0 else {
            return
        }
        externalConnectorWaitForAnyProcessExit(
            processIdentifiers: waiting,
            timeout: min(remaining, lolaSessionCancellationPollSeconds)
        )
    }
}

/// Ends the children that still run, then their groups, and only then reaps them and reads their output.
/// `terminatedAfterDuration` of a result says that this program ended the child.
func collectExternalConnectorProcessResults(
    _ processes: inout [RunningExternalConnectorProcess]
) -> [ExternalConnectorProcessResult] {
    let running = processes.filter { $0.isRunning() }.map(\.processIdentifier)
    terminateExternalConnectorProcessGroups(running)
    var ended: [(cleanupStatus: String, waitStatus: Int32?)] = []
    for index in processes.indices {
        let identifier = processes[index].processIdentifier
        // Kill the group before reading the pipes: a backgrounded child would otherwise hold them open.
        _ = externalConnectorHasExited(identifier, wait: true)
        let cleanupStatus = cleanupExternalConnectorProcessGroup(identifier)
        ended.append((cleanupStatus, processes[index].waitUntilExitStatus()))
    }
    // A descendant that left the group can hold a pipe open for ever.
    let drainDeadline = DispatchTime.now() + externalConnectorOutputDrainSeconds
    return processes.indices.map { index in
        let identifier = processes[index].processIdentifier
        return ExternalConnectorProcessResult(
            launched: true,
            processIdentifier: identifier,
            exitStatus: externalConnectorExitStatus(from: ended[index].waitStatus),
            terminatedAfterDuration: running.contains(identifier),
            standardOutputPrefix: processes[index].stdout.prefix(drainDeadline: drainDeadline),
            standardErrorPrefix: processes[index].stderr.prefix(drainDeadline: drainDeadline),
            waitStatusKnown: processes[index].waitStatusKnown,
            cleanupStatus: ended[index].cleanupStatus,
            terminationSignal: externalConnectorTerminationSignal(from: ended[index].waitStatus)
        )
    }
}

/// SIGTERM to every group at once, so that several children share one grace period, then SIGKILL.
private func terminateExternalConnectorProcessGroups(_ leaders: [pid_t]) {
    for leader in leaders {
        signalExternalConnectorProcessGroup(leader, SIGTERM, name: "SIGTERM")
    }
    waitForExternalConnectorExits(
        leaders,
        deadline: MonotonicDeadline(seconds: externalConnectorTerminateGraceSeconds),
        cancellation: nil
    )
    for leader in leaders where externalConnectorHasExited(leader, wait: false) == false {
        os_log(.error, "External connector process %{public}d did not exit after SIGTERM grace period", leader)
        signalExternalConnectorProcessGroup(leader, SIGKILL, name: "SIGKILL")
    }
}

private func signalExternalConnectorProcessGroup(_ leader: pid_t, _ number: Int32, name: String) {
    guard let error = ExternalConnectorChildGroups.shared.signal(leader, number) else { return }
    os_log(
        .error,
        "%{public}@ to external connector process group %{public}d failed with errno %{public}d",
        name,
        leader,
        error
    )
}

/// Kills what an exited but not yet reaped child left in its group.
private func cleanupExternalConnectorProcessGroup(_ leader: pid_t) -> String {
    switch ExternalConnectorChildGroups.shared.signal(leader, SIGKILL) {
    case nil:
        return "forced-kill"
    // macOS answers EPERM for a group whose only member is the exited leader.
    case EPERM, ESRCH:
        return "completed"
    case let error?:
        return "failed: SIGKILL process group \(leader) errno \(error)"
    }
}

private func externalConnectorWaitForAnyProcessExit(
    processIdentifiers: [pid_t],
    timeout: TimeInterval
) {
    let queue = kqueue()
    guard queue >= 0 else {
        Thread.sleep(forTimeInterval: timeout)
        return
    }
    defer { close(queue) }

    var events = processIdentifiers.map { processIdentifier in
        kevent(
            ident: UInt(processIdentifier),
            filter: Int16(EVFILT_PROC),
            flags: UInt16(EV_ADD | EV_ENABLE | EV_ONESHOT),
            fflags: UInt32(NOTE_EXIT),
            data: 0,
            udata: nil
        )
    }
    // A child that exited meanwhile cannot be registered; the caller sees that at once.
    guard kevent(queue, &events, Int32(events.count), nil, 0, nil) == 0 else {
        return
    }
    var event = kevent()
    var wait = externalConnectorTimeSpec(seconds: timeout)
    // An interrupted wait ends early; the caller comes back with what is left of its time.
    _ = kevent(queue, nil, 0, &event, 1, &wait)
}

private func externalConnectorTimeSpec(seconds: TimeInterval) -> timespec {
    let boundedSeconds = max(0, seconds)
    return timespec(
        tv_sec: Int(boundedSeconds),
        tv_nsec: Int((boundedSeconds - floor(boundedSeconds)) * 1_000_000_000)
    )
}
