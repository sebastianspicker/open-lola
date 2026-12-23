import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Executes connector launch and auxiliary process plans, then assembles their runtime evidence.
import Darwin
import Foundation

func runExternalAuxiliaryProcessGroup(
    plan: ExternalConnectorLaunchPlan,
    durationSeconds: Int,
    processRunner: any ExternalConnectorProcessRunning = RealExternalConnectorProcessRunner(),
    cancellation: LoLaSessionCancellation? = nil
) -> [ExternalConnectorProcessResult] {
    let invocations = plan.auxiliaryProcesses.map {
        ExternalConnectorProcessInvocation(
            executable: $0.executable,
            arguments: $0.arguments,
            connector: plan.connector,
            role: plan.role
        )
    }
    guard !invocations.isEmpty else {
        return []
    }
    return processRunner.run(
        invocations: invocations, durationSeconds: durationSeconds, cancellation: cancellation
    )
}

struct ExternalConnectorProcessInvocation: Equatable, Sendable {
    var executable: String
    var arguments: [String]
    var connector: ExternalConnectorKind
    var role: ExternalConnectorSessionRole
}

// Single production conformer by design; tests inject this seam to exercise
// process-group result, cleanup, and auxiliary-process failure paths without
// launching external connector binaries.
protocol ExternalConnectorProcessRunning: Sendable {
    func run(
        invocations: [ExternalConnectorProcessInvocation],
        durationSeconds: Int,
        cancellation: LoLaSessionCancellation?
    ) -> [ExternalConnectorProcessResult]
}

/// A child that exited by itself while its session was still running.
struct ExternalConnectorEarlyExit: Sendable {
    var executable: String
    var exitStatus: Int32?
    var terminationSignal: Int32?
    var errorLine: String

    var notice: String {
        let how = terminationSignal.map(externalConnectorSignalDescription)
            ?? "exited with status \(exitStatus ?? -1)"
        return "NOTICE: \(executable) \(how) while the session was running; the rest of the session goes on."
            + (errorLine.isEmpty ? "" : " \(errorLine)")
    }
}

struct RealExternalConnectorProcessRunner: ExternalConnectorProcessRunning {
    var onEarlyExit: @Sendable (ExternalConnectorEarlyExit) -> Void = { exit in
        fputs(exit.notice + "\n", stderr)
    }

    func run(
        invocations: [ExternalConnectorProcessInvocation],
        durationSeconds: Int,
        cancellation: LoLaSessionCancellation? = nil
    ) -> [ExternalConnectorProcessResult] {
        var failed: [Int: ExternalConnectorProcessResult] = [:]
        var running: [(index: Int, process: RunningExternalConnectorProcess)] = []

        for (index, invocation) in invocations.enumerated() {
            guard cancellation?.isCancelled != true else {
                failed[index] = ExternalConnectorProcessResult(
                    launched: false, error: externalConnectorProcessNotStartedByStop
                )
                continue
            }
            do {
                running.append((index, try startExternalConnectorProcess(
                    ExternalConnectorProcessRunConfiguration(
                        executable: invocation.executable,
                        arguments: invocation.arguments,
                        environment: [
                            "OPEN_LOLA_EXTERNAL_CONNECTOR": invocation.connector.rawValue,
                            "OPEN_LOLA_EXTERNAL_CONNECTOR_ROLE": invocation.role.rawValue
                        ]
                    )
                )))
            } catch {
                failed[index] = ExternalConnectorProcessResult(
                    launched: false,
                    error: "failed to launch \(invocation.executable) for \(invocation.connector.rawValue): \(error)"
                )
            }
        }

        var processes = running.map(\.process)
        let deadline = MonotonicDeadline(seconds: TimeInterval(max(1, durationSeconds)))
        waitForExternalConnectorExits(
            processes.map(\.processIdentifier),
            deadline: deadline,
            cancellation: cancellation
        ) { identifier in
            guard deadline.hasTimeRemaining, cancellation?.isCancelled != true,
                  let position = processes.firstIndex(where: { $0.processIdentifier == identifier }) else {
                return
            }
            onEarlyExit(externalConnectorEarlyExit(
                processes[position], executable: invocations[running[position].index].executable
            ))
        }

        for (index, result) in zip(running.map(\.index), collectExternalConnectorProcessResults(&processes)) {
            failed[index] = result
        }
        let missingResult = ExternalConnectorProcessResult(launched: false, error: "process result missing")
        return invocations.indices.map { failed[$0] ?? missingResult }
    }
}

private func externalConnectorEarlyExit(
    _ process: RunningExternalConnectorProcess,
    executable: String
) -> ExternalConnectorEarlyExit {
    // The last of its error output may still be on the way through the pipe.
    let outputDeadline = MonotonicDeadline(seconds: 0.1)
    while process.stderr.captured().isEmpty, outputDeadline.hasTimeRemaining {
        Thread.sleep(forTimeInterval: 0.005)
    }
    var information = siginfo_t()
    var exitStatus: Int32?
    var signal: Int32?
    // Read, not reaped: the group is cleaned up with the others at the end.
    if waitid(P_PID, id_t(process.processIdentifier), &information, WEXITED | WNOWAIT | WNOHANG) == 0 {
        if information.si_code == CLD_EXITED {
            exitStatus = information.si_status
        } else {
            signal = information.si_status
        }
    }
    return ExternalConnectorEarlyExit(
        executable: executable,
        exitStatus: exitStatus,
        terminationSignal: signal,
        errorLine: process.stderr.captured().split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    )
}
