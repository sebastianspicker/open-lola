// Translates MilestoneExternalConnectorCommands command syntax into core API calls, keeping CLI parsing independent from domain services.
import Foundation
import OpenLolaCore

func handleMilestoneExternalConnectorCommand(_ arguments: [String]) throws -> Bool {
    if try handleMilestoneExternalConnectorCoreCommand(arguments) { return true }
    if try handleMilestoneExternalConnectorNmpCommand(arguments) { return true }
    return false
}

private func handleMilestoneExternalConnectorCoreCommand(_ arguments: [String]) throws -> Bool {
    switch arguments {
    case ["external-connector-synthetic-smoke"]:
        let report = ExternalConnectorSyntheticSmoke.run()
        try report.validate()
        print(try report.prettyJSONString())
        print("source-level-verdict: \(report.sourceLevelVerdict.rawValue)")
        print("real-world-verdict: \(report.realWorldVerdict.rawValue)")
        printVerdict(report.verdict)
    case let args where args.count == 3 && args[0] == "external-connector-report-run" && args[1] == "--output":
        let report = ExternalConnectorSyntheticSmoke.run()
        try writeValidatedReport(report, to: args[2])
        print("external connector report written: \(args[2])")
        print("connectors: \(report.connectors.count)")
        print("source-level-verdict: \(report.sourceLevelVerdict.rawValue)")
        print("real-world-verdict: \(report.realWorldVerdict.rawValue)")
        printVerdict(report.verdict)
    case let args where args.first == "external-connector-session-run":
        try runExternalConnectorSessionCommand(args)
    case let args where args.first == "external-connector-connection-plan-run":
        try runExternalConnectorConnectionPlanCommand(args)
    case let args where args.first == "external-connector-executable-preflight-run":
        try runExternalConnectorExecutablePreflightCommand(args)
    default:
        return false
    }
    return true
}

private func handleMilestoneExternalConnectorNmpCommand(_ arguments: [String]) throws -> Bool {
    switch arguments {
    case let args where args.first == "external-connector-nmp-plan-run":
        try runExternalConnectorNmpPlanCommand(args)
    case let args where args.first == "external-connector-nmp-preflight-run":
        try runExternalConnectorNmpPreflightCommand(args)
    case let args where args.first == "external-connector-nmp-endpoint-run":
        try runExternalConnectorNmpEndpointCommand(args)
    case let args where args.first == "external-connector-nmp-workflow-run":
        try runExternalConnectorNmpWorkflowCommand(args)
    default:
        return false
    }
    return true
}

private func runExternalConnectorSessionCommand(_ args: [String]) throws {
    let configuration = try ExternalConnectorSessionConfiguration.parse(Array(args.dropFirst()))
    for notice in configuration.operatorNotices(durationSecondsWasExplicit: args.contains("--duration-seconds")) {
        if configuration.dryRun { print(notice) }
        printOperatorNotices([notice])
    }
    // The monitor stays installed while the report is written, so that a second signal still ends the program.
    let (cancellation, stopMonitor) = makeExternalConnectorStopMonitor()
    defer { stopMonitor.invalidate() }
    let report = try ExternalConnectorAppKitSessionRunner.run(
        configuration: configuration,
        cancellation: cancellation
    )
    try writeValidatedReport(report, to: configuration.outputPath)
    print("external connector session report written: \(configuration.outputPath)")
    print("connector: \(report.connector.rawValue)")
    print("role: \(report.role.rawValue)")
    print("dry-run: \(report.dryRun)")
    if let outcome = report.outcome {
        print("outcome: \(outcome.kind.rawValue)" + (outcome.reason.map { " (\($0))" } ?? ""))
    }
    printVerdict(report.verdict)
    if report.verdict == .fail {
        throw CommandError.runFailed(report.runtimeError ?? "connector session failed")
    }
}

private func printOperatorNotices(_ notices: [String]) {
    for notice in notices {
        FileHandle.standardError.write(Data((notice + "\n").utf8))
    }
}

/// The first SIGINT or SIGTERM ends the running session, which then reports as usual; a second one ends
/// the child processes and the program at once.
private func makeExternalConnectorStopMonitor() -> (LoLaSessionCancellation, ManagedProcessStopMonitor) {
    let cancellation = LoLaSessionCancellation()
    return (cancellation, ManagedProcessStopMonitor(observer: cancellation.signalObserver()))
}

private func runExternalConnectorConnectionPlanCommand(_ args: [String]) throws {
    let configuration = try ExternalConnectorConnectionPlanConfiguration.parse(Array(args.dropFirst()))
    printOperatorNotices(configuration.operatorNotices())
    let report = try ExternalConnectorConnectionPlanRunner.run(configuration: configuration)
    try writeValidatedReport(report, to: configuration.outputPath)
    print("external connector connection plan written: \(configuration.outputPath)")
    print("connector: \(report.connector.rawValue)")
    print("endpoints: \(report.endpoints.count)")
    printVerdict(report.verdict)
}

private func runExternalConnectorExecutablePreflightCommand(_ args: [String]) throws {
    let configuration = try ExternalConnectorExecutablePreflightConfiguration.parse(Array(args.dropFirst()))
    let report = ExternalConnectorExecutablePreflightRunner.run(configuration: configuration)
    try writeValidatedReport(report, to: configuration.outputPath)
    print("external connector executable preflight written: \(configuration.outputPath)")
    print("probes: \(report.probes.count)")
    print("failing-probes: \(report.probes.filter { $0.verdict == .fail }.count)")
    printVerdict(report.verdict)
}

private func runExternalConnectorNmpPlanCommand(_ args: [String]) throws {
    let configuration = try ExternalConnectorNmpPlanConfiguration.parse(Array(args.dropFirst()))
    printOperatorNotices(configuration.operatorNotices())
    let report = try ExternalConnectorNmpPlanRunner.run(configuration: configuration)
    try writeValidatedReport(report, to: configuration.outputPath)
    print("external connector NMP plan written: \(configuration.outputPath)")
    print("connectors: \(report.connectors.count)")
    print("plans: \(report.plans.count)")
    printVerdict(report.verdict)
}

private func runExternalConnectorNmpPreflightCommand(_ args: [String]) throws {
    let configuration = try ExternalConnectorNmpPreflightConfiguration.parse(Array(args.dropFirst()))
    let plan = try ExternalConnectorNmpPlanReport.readValidated(fromPath: configuration.planPath)
    let report = try ExternalConnectorNmpPreflightRunner.run(configuration: configuration, plan: plan)
    try writeValidatedReport(report, to: configuration.outputPath)
    print("external connector NMP preflight written: \(configuration.outputPath)")
    print("plan: \(report.planID)")
    print("results: \(report.results.count)")
    printVerdict(report.verdict)
}

private func runExternalConnectorNmpEndpointCommand(_ args: [String]) throws {
    let configuration = try ExternalConnectorNmpEndpointRunConfiguration.parse(Array(args.dropFirst()))
    let plan = try ExternalConnectorNmpPlanReport.readValidated(fromPath: configuration.planPath)
    let preflight = try configuration.preflightPath.map {
        try ExternalConnectorNmpPreflightReport.readValidated(fromPath: $0)
    }
    let (cancellation, stopMonitor) = makeExternalConnectorStopMonitor()
    defer { stopMonitor.invalidate() }
    let report = try ExternalConnectorNmpEndpointRunRunner.run(
        configuration: configuration,
        plan: plan,
        preflight: preflight,
        cancellation: cancellation
    )
    try writeValidatedReport(report, to: configuration.outputPath)
    print("external connector NMP endpoint run written: \(configuration.outputPath)")
    print("plan: \(report.planID)")
    print("side: \(report.side.rawValue)")
    print("results: \(report.results.count)")
    printNmpEndpointResults(report)
    printVerdict(report.verdict)
    try throwIfNmpRunFailed(report.verdict, endpointRun: report)
}

private func printNmpEndpointResults(_ report: ExternalConnectorNmpEndpointRunReport) {
    for result in report.results {
        let outcome = result.error.map { "error: \($0)" } ?? result.report?.verdict.rawValue
            ?? (result.notStarted == true ? "not started" : "no report")
        print("endpoint \(result.endpointID): \(outcome)")
    }
}

/// Called after all files are written, so a failed run keeps its evidence and still ends with an error.
private func throwIfNmpRunFailed(
    _ verdict: MeasurementVerdict,
    endpointRun: ExternalConnectorNmpEndpointRunReport
) throws {
    guard verdict == .fail else { return }
    let failures = endpointRun.results.compactMap { result -> String? in
        if let error = result.error { return "\(result.endpointID): \(error)" }
        guard result.report?.verdict == .fail else { return nil }
        return "\(result.endpointID): \(result.report?.runtimeError ?? "connector session failed")"
    }
    throw CommandError.runFailed(failures.joined(separator: "; "))
}

private func runExternalConnectorNmpWorkflowCommand(_ args: [String]) throws {
    let configuration = try ExternalConnectorNmpWorkflowConfiguration.parse(Array(args.dropFirst()))
    printOperatorNotices(configuration.planConfiguration.operatorNotices())
    let (cancellation, stopMonitor) = makeExternalConnectorStopMonitor()
    defer { stopMonitor.invalidate() }
    let report = try ExternalConnectorNmpWorkflowRunner.run(
        configuration: configuration,
        willRunEndpoints: { plan, preflight in
            try writeValidatedReport(plan, to: configuration.planPath)
            try writeValidatedReport(preflight, to: configuration.preflightPath)
        },
        cancellation: cancellation
    )
    try report.validate()
    try writeJSONData(try report.endpointRun.prettyJSONData(), to: report.endpointRunPath)
    try writeJSONData(try report.prettyJSONData(), to: configuration.outputPath)
    print("external connector NMP workflow written: \(configuration.outputPath)")
    print("plan: \(report.planPath)")
    print("preflight: \(report.preflightPath)")
    print("endpoint-run: \(report.endpointRunPath)")
    print("side: \(report.side.rawValue)")
    printNmpEndpointResults(report.endpointRun)
    printVerdict(report.verdict)
    try throwIfNmpRunFailed(report.verdict, endpointRun: report.endpointRun)
}
