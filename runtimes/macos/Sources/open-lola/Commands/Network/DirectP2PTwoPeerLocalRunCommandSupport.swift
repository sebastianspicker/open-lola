// Maps DirectP2PTwoPeerLocalRunCommandSupport CLI input into core calls, keeping argument normalization outside domain services.
import Dispatch
import Darwin
import Foundation
import OpenLolaCore

private let directP2PTwoPeerRunTimeoutSlackSeconds = 10

func runDirectP2PTwoPeerLocalRunCommand(_ arguments: [String]) throws {
    let options = try DirectP2PTwoPeerLocalRunOptions.parse(arguments)
    let plan = try DirectPeerTwoPeerRunPlanReport.readValidated(fromPath: options.planPath)
    try createDirectP2PPrivateDirectory(atPath: plan.runDirectory)
    let run = options.execute
        ? try runDirectP2PTwoPeerLocalProcesses(plan: plan, options: options)
        : nil
    let processResults = run?.results
    var aggregateFailureReason: String?
    let aggregateReportPath = processResults.flatMap {
        do {
            return try writeAggregatePrototypeReport(plan: plan, processResults: $0)
        } catch {
            aggregateFailureReason = String(describing: error)
            return nil
        }
    }
    var reportRequest = DirectPeerTwoPeerLocalRunReportRequest(plan: plan, executed: options.execute)
    reportRequest.processResults = processResults
    reportRequest.aggregateReportPath = aggregateReportPath
    reportRequest.aggregateExecuted = aggregateReportPath != nil
    reportRequest.aggregateFailureReason = aggregateFailureReason
    reportRequest.executionMode = options.executionMode
    reportRequest.remoteTargets = options.remoteTargets(for: plan)
    reportRequest.connectionPreflightRequired = options.requirePreflight
    reportRequest.stoppedBySignal = run?.stopSignalName
    let report = try DirectPeerTwoPeerLocalRunReportBuilder.makeReport(request: reportRequest)
    try writeJSONData(try report.prettyJSONData(), to: options.outputPath)
    print("direct P2P two-peer supervisor report written: \(options.outputPath)")
    print("executed: \(report.executed)")
    print("executionMode: \(report.executionMode.rawValue)")
    print("processes: \(report.processResults.count)")
    if let aggregateReportPath = report.aggregateReportPath {
        print("aggregateReport: \(aggregateReportPath)")
    }
    if let aggregateFailureReason {
        print("aggregateFailure: \(aggregateFailureReason)")
    }
    if report.executed {
        for result in report.processResults {
            let exitCode = result.exitCode.map(String.init) ?? "none"
            print("peer \(result.peerID): exit \(exitCode), error log \(result.stderrPath ?? "none")")
            if let reason = result.refusalReason {
                print("peer \(result.peerID): session refused by the other peer: \(reason)")
            }
        }
    }
    printVerdict(report.verdict)
    if report.verdict == .fail {
        throw CommandError.runFailed("a peer ended with a non-zero exit code")
    }
}

private func runDirectP2PTwoPeerLocalProcesses(
    plan: DirectPeerTwoPeerRunPlanReport,
    options: DirectP2PTwoPeerLocalRunOptions
) throws -> (results: [DirectPeerTwoPeerLocalRunProcessResult], stopSignalName: String?) {
    try validateDirectP2PTwoPeerPreflight(plan: plan, options: options)
    try validateDirectP2PSSHArtifactPaths(plan: plan, options: options)
    let stopMonitor = ManagedProcessStopMonitor()
    defer { stopMonitor.invalidate() }
    let responderCommands = plan.commands.filter { $0.role == .responder }
    let initiatorCommands = plan.commands.filter { $0.role == .initiator }
    guard responderCommands.count == 1, initiatorCommands.count == 1 else {
        throw CommandError.invalidArgument("plan must contain one responder and one initiator")
    }
    // Everything that can be refused is checked before the ready file is removed and before anything starts.
    let runTimeoutSeconds = try directP2PTwoPeerRunTimeoutSeconds(plan: plan)
    let preparedResponder = try prepareDirectP2PProcess(
        command: responderCommands[0],
        options: options,
        readyFilePath: directP2PReadyFilePath(runDirectory: plan.runDirectory, peerID: responderCommands[0].peerID)
    )
    let preparedInitiator = try prepareDirectP2PProcess(
        command: initiatorCommands[0],
        options: options,
        readyFilePath: nil
    )
    try removeStaleDirectP2PReadyFile(command: responderCommands[0], runDirectory: plan.runDirectory, options: options)
    var started: [RunningDirectP2PProcess] = []
    // No way out of this function leaves a peer running unattended.
    defer {
        if started.contains(where: { $0.process.isRunning }) {
            terminateExpiredDirectP2PProcesses(started)
        }
    }
    let responder = try startDirectP2PProcess(preparedResponder, runDirectory: plan.runDirectory, options: options)
    started.append(responder)
    stopMonitor.track(responder.process)
    try waitForDirectP2PReadyFile(responder, timeoutMilliseconds: options.readinessDelayMilliseconds)
    if let signalName = stopMonitor.receivedSignalName {
        throw CommandError.invalidArgument("stopped by operator (\(signalName)) before the initiator started")
    }
    let initiator = try startDirectP2PProcess(preparedInitiator, runDirectory: plan.runDirectory, options: options)
    started.append(initiator)
    stopMonitor.track(initiator.process)
    let deadline = DispatchTime.now() + .seconds(runTimeoutSeconds)
    if !waitForDirectP2PProcessesToExit([initiator, responder], deadline: deadline) {
        terminateExpiredDirectP2PProcesses([initiator, responder])
    }
    let results = [
        responder.result(
            exitCode: directP2PExitCode(for: responder.process),
            options: options,
            runDirectory: plan.runDirectory
        ),
        initiator.result(
            exitCode: directP2PExitCode(for: initiator.process),
            options: options,
            runDirectory: plan.runDirectory
        )
    ]
    return (results, stopMonitor.receivedSignalName)
}

private func validateDirectP2PTwoPeerPreflight(
    plan: DirectPeerTwoPeerRunPlanReport,
    options: DirectP2PTwoPeerLocalRunOptions
) throws {
    guard options.execute else { return }
    if DirectPeerTwoPeerRunPreflight.requiresConnectionPreflight(
        execute: options.execute,
        requirePreflight: options.requirePreflight
    ) {
        try validateConnectionPreflight(options.connectionPreflightReportPath, for: plan)
    }
    let checks = DirectPeerTwoPeerRunPreflight.makeChecks(
        plan: plan,
        executionMode: options.executionMode,
        remoteTargets: options.remoteTargets(for: plan)
    )
    let failures = checks.filter { !$0.passed && $0.severity == .fail }
    if !failures.isEmpty {
        throw CommandError.invalidArgument("preflight failed: \(failures.map(\.id).joined(separator: ","))")
    }
}

/// SSH mode uses the plan's paths on both Macs, so check them all before any peer starts.
private func validateDirectP2PSSHArtifactPaths(
    plan: DirectPeerTwoPeerRunPlanReport,
    options: DirectP2PTwoPeerLocalRunOptions
) throws {
    guard options.executionMode == .ssh else { return }
    for command in plan.commands {
        let paths = [
            command.outputReportPath,
            directP2PArgumentValue("--rx-proof-output", in: command.arguments),
            directP2PReadyFilePath(runDirectory: plan.runDirectory, peerID: command.peerID)
        ]
        for path in paths.compactMap({ $0 }) {
            try DirectPeerTwoPeerRunPathPolicy.validateSSHRunArtifactPath(path)
        }
    }
}

private func directP2PTwoPeerRunTimeoutSeconds(plan: DirectPeerTwoPeerRunPlanReport) throws -> Int {
    let requestedSeconds = try plan.commands.flatMap { command in
        try [
            directP2PBoundedDuration("--duration-seconds", in: command.arguments),
            directP2PBoundedDuration("--timeout-seconds", in: command.arguments)
        ].compactMap { $0 }
    }.max() ?? 1
    let (timeoutSeconds, overflow) = requestedSeconds.addingReportingOverflow(
        directP2PTwoPeerRunTimeoutSlackSeconds
    )
    guard !overflow, timeoutSeconds > 0 else {
        throw CommandError.invalidArgument("direct P2P child run timeout overflow")
    }
    return timeoutSeconds
}

private func directP2PBoundedDuration(_ name: String, in arguments: [String]) throws -> Int? {
    guard let value = directP2PArgumentValue(name, in: arguments) else { return nil }
    guard let seconds = Int(value), (1...directPeerMaximumTimeoutSeconds).contains(seconds) else {
        throw CommandError.invalidArgument("invalid or excessive \(name); maximum is \(directPeerMaximumTimeoutSeconds) seconds")
    }
    return seconds
}

private func createDirectP2PPrivateDirectory(atPath path: String) throws {
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(
        at: directory,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700]
    )
    var metadata = stat()
    guard lstat(directory.path, &metadata) == 0,
          metadata.st_mode & S_IFMT == S_IFDIR else {
        throw CommandError.invalidArgument("run directory must be a real directory: \(path)")
    }
    guard chmod(directory.path, 0o700) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

private func writeAggregatePrototypeReport(
    plan: DirectPeerTwoPeerRunPlanReport,
    processResults: [DirectPeerTwoPeerLocalRunProcessResult]
) throws -> String? {
    guard processResults.allSatisfy({ $0.exitCode == 0 }) else {
        return nil
    }
    let peerA = try aggregatePeerInput(role: .initiator, processResults: processResults)
    let peerB = try aggregatePeerInput(role: .responder, processResults: processResults)
    let peerAReport = try loadJSON(DirectPeerSessionReport.self, from: peerA.reportPath)
    let peerBReport = try loadJSON(DirectPeerSessionReport.self, from: peerB.reportPath)
    let peerAProof = try loadJSON(DirectPeerSessionReceiveProofArtifact.self, from: peerA.receiveProofPath)
    let peerBProof = try loadJSON(DirectPeerSessionReceiveProofArtifact.self, from: peerB.receiveProofPath)
    let report = try DirectPeerTwoPeerPrototypeReportBuilder.makeReport(
        peerAReportPath: peerA.reportPath,
        peerAReport: peerAReport,
        peerARXProofPath: peerA.receiveProofPath,
        peerARXProof: peerAProof,
        peerBReportPath: peerB.reportPath,
        peerBReport: peerBReport,
        peerBRXProofPath: peerB.receiveProofPath,
        peerBRXProof: peerBProof
    )
    let outputPath = "\(plan.runDirectory)/m06-direct-p2p-two-peer-prototype.json"
    try writeJSONData(try report.prettyJSONData(), to: outputPath)
    return outputPath
}

private func validateConnectionPreflight(
    _ path: String?,
    for plan: DirectPeerTwoPeerRunPlanReport
) throws {
    guard let path, !path.isEmpty else {
        throw CommandError.invalidArgument("missing --connection-preflight-report")
    }
    let report = try MacToMacConnectionEstablishmentReport.readValidated(fromPath: path)
    guard report.verdict == .pass else {
        throw CommandError.invalidArgument("connection preflight did not pass: \(report.verdict.rawValue)")
    }
    do {
        try DirectPeerTwoPeerPreflightBindingValidator.validate(report: report, for: plan)
    } catch {
        throw CommandError.invalidArgument("connection preflight does not bind to plan: \(error)")
    }
}

private func aggregatePeerInput(
    role: DirectPeerSessionManualRole,
    processResults: [DirectPeerTwoPeerLocalRunProcessResult]
) throws -> (reportPath: String, receiveProofPath: String) {
    guard let result = processResults.first(where: { $0.role == role }) else {
        throw CommandError.invalidArgument("missing aggregate peer result for \(role.rawValue)")
    }
    let artifacts = try DirectPeerTwoPeerChildArtifactResolver.resolve(result)
    return (artifacts.reportPath, artifacts.receiveProofPath)
}

func collectArtifactsIfNeeded(
    command: DirectPeerTwoPeerRunCommand,
    exitCode: Int,
    options: DirectP2PTwoPeerLocalRunOptions,
    runDirectory: String,
    remoteTarget: String?
) throws -> (reportPath: String?, receiveProofPath: String?) {
    guard options.executionMode == .ssh, exitCode == 0, let remoteTarget else {
        return (nil, nil)
    }
    let collectionDirectory = "\(runDirectory)/collected"
    try createDirectP2PPrivateDirectory(atPath: collectionDirectory)
    let localReportPath = "\(collectionDirectory)/\(command.peerID)-report.json"
    let localRXProofPath = "\(collectionDirectory)/\(command.peerID)-rx-proof.json"
    let remoteRXProofPath = directP2PArgumentValue("--rx-proof-output", in: command.arguments)
    try runSCP(
        executable: options.scpExecutable,
        remoteTarget: remoteTarget,
        remotePath: command.outputReportPath,
        localPath: localReportPath
    )
    guard let remoteRXProofPath else {
        return (localReportPath, nil)
    }
    do {
        try runSCP(
            executable: options.scpExecutable,
            remoteTarget: remoteTarget,
            remotePath: remoteRXProofPath,
            localPath: localRXProofPath
        )
        return (localReportPath, localRXProofPath)
    } catch {
        print("warning: rx-proof collection skipped for \(command.peerID): \(error)")
        return (localReportPath, nil)
    }
}

private func runSCP(
    executable: String,
    remoteTarget: String,
    remotePath: String,
    localPath: String
) throws {
    let remoteSource = try DirectPeerTwoPeerRunPathPolicy.scpSourceArgument(
        remoteTarget: remoteTarget,
        remotePath: remotePath
    )
    let destination = try directP2PAtomicSCPDestination(localPath: localPath)
    defer { try? FileManager.default.removeItem(at: destination.temporaryURL) }
    let exitCode = try ManagedProcessRunner.runToExit(
        executable: executable,
        arguments: [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=10",
            "-o", "ConnectionAttempts=1",
            "--", remoteSource, destination.temporaryURL.path
        ],
        timeoutSeconds: 30
    )
    guard exitCode == 0 else {
        throw CommandError.invalidArgument("scp failed for \(remoteTarget):\(remotePath)")
    }
    try directP2PRejectSymlinkOrNonRegularFile(at: destination.temporaryURL)
    try directP2PRejectSymlinkDestination(at: destination.finalURL)
    guard rename(destination.temporaryURL.path, destination.finalURL.path) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

private func directP2PAtomicSCPDestination(localPath: String) throws -> (finalURL: URL, temporaryURL: URL) {
    let finalURL = URL(fileURLWithPath: localPath)
    try DirectPeerTwoPeerRunPathPolicy.validateLocalArtifactDestination(localPath)
    let leaf = finalURL.lastPathComponent
    let temporaryURL = finalURL.deletingLastPathComponent()
        .appendingPathComponent(".\(leaf).\(UUID().uuidString).tmp")
    return (finalURL, temporaryURL)
}

private func directP2PRejectSymlinkDestination(at url: URL) throws {
    var metadata = stat()
    guard lstat(url.path, &metadata) != 0 || metadata.st_mode & S_IFMT != S_IFLNK else {
        throw CommandError.invalidArgument("SCP output destination must not be a symbolic link: \(url.path)")
    }
}

private func directP2PRejectSymlinkOrNonRegularFile(at url: URL) throws {
    var metadata = stat()
    guard lstat(url.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else {
        throw CommandError.invalidArgument("SCP temporary output is not a regular file: \(url.path)")
    }
}

private func directP2PArgumentValue(_ name: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else {
        return nil
    }
    let value = arguments[index + 1]
    return value.hasPrefix("--") ? nil : value
}
