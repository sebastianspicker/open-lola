import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Loads NMP plan artifacts and resolves the endpoint configuration selected for execution.
import Foundation

func validateNmpEndpointPreflight(
    configuration: ExternalConnectorNmpEndpointRunConfiguration,
    plan: ExternalConnectorNmpPlanReport,
    preflight: ExternalConnectorNmpPreflightReport?
) throws {
    guard let preflight else {
        return
    }
    guard preflight.planID == plan.id else {
        throw ExternalConnectorSessionError.emptyField("preflight.planID")
    }
    guard preflight.planPath == configuration.planPath else {
        throw ExternalConnectorSessionError.emptyField("preflight.planPath")
    }
    guard preflight.verdict != .fail else {
        let failed = preflight.results.flatMap { $0.report?.probes.filter { $0.verdict == .fail } ?? [] }
        let names = failed.map { "\($0.label) (\($0.executable)): \($0.notes)" }
        throw ExternalConnectorSessionError.preflightFailed(
            "preflight failed, nothing was started. " + names.joined(separator: " ")
        )
    }
}

func nmpEndpointRunNotes(
    side: ExternalConnectorConnectionSide,
    preflight: ExternalConnectorNmpPreflightReport?
) -> String {
    let preflightText = preflight == nil
        ? " No preflight report was supplied, so endpoint commands use the executable paths embedded in the plan."
        : [
            " Supplied preflight evidence is used to propagate discovered UltraGrid",
            "and JackTrip executable paths into endpoint commands."
        ].joined(separator: " ")
    let sideText = side == .both
        ? "both local and remote side"
        : "the \(side.rawValue) side"
    return [
        "Runs \(sideText) endpoints embedded in an NMP A/V plan.\(preflightText)",
        "This aggregates process/session attempts; PASS remains blocked until",
        "measured bidirectional media evidence exists."
    ].joined(separator: " ")
}

func selectedNmpEndpoints(
    plan: ExternalConnectorNmpPlanReport,
    side: ExternalConnectorConnectionSide
) -> [ExternalConnectorConnectionEndpoint] {
    let endpoints = plan.plans.flatMap(\.endpoints)
    guard side != .both else {
        return endpoints
    }
    return endpoints.filter { $0.side == side }
}

typealias NmpEndpointSessionRun =
    @Sendable (ExternalConnectorSessionConfiguration) throws -> ExternalConnectorSessionReport

func runEndpoint(
    _ endpoint: ExternalConnectorConnectionEndpoint,
    dryRunOverride: Bool?,
    executableOverrides: ExternalConnectorNmpExecutableOverrides?,
    cancellation: LoLaSessionCancellation? = nil,
    runSession: NmpEndpointSessionRun
) -> ExternalConnectorNmpEndpointRunResult {
    let command = nmpEndpointCommand(
        endpoint.command,
        dryRunOverride: dryRunOverride,
        connector: endpoint.plan.connector,
        executableOverrides: executableOverrides
    )
    var result = ExternalConnectorNmpEndpointRunResult(
        connector: endpoint.plan.connector,
        endpointID: endpoint.id,
        side: endpoint.side,
        direction: endpoint.direction,
        role: endpoint.role,
        command: command
    )
    guard cancellation?.isCancelled != true else {
        result.notStarted = true
        return result
    }
    // One endpoint that fails must not lose the results of the others.
    do {
        result.report = try runSession(ExternalConnectorSessionConfiguration.parse(Array(command.dropFirst())))
    } catch {
        result.error = String(describing: error)
    }
    return result
}

func runEndpointsConcurrently(
    _ endpoints: [ExternalConnectorConnectionEndpoint],
    dryRunOverride: Bool?,
    preflight: ExternalConnectorNmpPreflightReport?,
    prepareAppKit: @MainActor () -> Void = ExternalConnectorAppKitSessionRunner.prepareApplication,
    cancellation: LoLaSessionCancellation = LoLaSessionCancellation(),
    runSession: NmpEndpointSessionRun? = nil
) throws -> [ExternalConnectorNmpEndpointRunResult] {
    let runSession: NmpEndpointSessionRun = runSession ?? {
        try ExternalConnectorSessionRunner.run(configuration: $0, cancellation: cancellation)
    }
    let batch: @Sendable () throws -> [ExternalConnectorNmpEndpointRunResult] = {
        try orderedNmpEndpointConnectors(endpoints).flatMap { connector in
            try runConnectorEndpointsConcurrently(
                endpoints.enumerated().filter { $0.element.plan.connector == connector },
                dryRunOverride: dryRunOverride,
                preflight: preflight,
                cancellation: cancellation,
                runSession: runSession
            )
        }
    }
    // Preview windows are served by the main queue, which has to keep running while any endpoint works.
    guard Thread.isMainThread,
          endpoints.contains(where: { nmpEndpointShowsAppKitPreview($0, dryRunOverride: dryRunOverride) }) else {
        return try batch()
    }
    MainActor.assumeIsolated { prepareAppKit() }
    return try runWhilePumpingMainRunLoop(batch)
}

private func nmpEndpointShowsAppKitPreview(
    _ endpoint: ExternalConnectorConnectionEndpoint,
    dryRunOverride: Bool?
) -> Bool {
    let command = nmpEndpointCommand(
        endpoint.command,
        dryRunOverride: dryRunOverride,
        connector: endpoint.plan.connector,
        executableOverrides: nil
    )
    // A command that does not parse is reported by the run of its endpoint.
    guard let session = try? ExternalConnectorSessionConfiguration.parse(Array(command.dropFirst())) else {
        return false
    }
    return requiresAppKitSessionRunLoop(session)
}

func orderedNmpEndpointConnectors(
    _ endpoints: [ExternalConnectorConnectionEndpoint]
) -> [ExternalConnectorKind] {
    var seen: Set<ExternalConnectorKind> = []
    return endpoints.compactMap { endpoint in
        let connector = endpoint.plan.connector
        guard !seen.contains(connector) else {
            return nil
        }
        seen.insert(connector)
        return connector
    }
}

func runConnectorEndpointsConcurrently(
    _ endpoints: [(offset: Int, element: ExternalConnectorConnectionEndpoint)],
    dryRunOverride: Bool?,
    preflight: ExternalConnectorNmpPreflightReport?,
    cancellation: LoLaSessionCancellation? = nil,
    runSession: @escaping NmpEndpointSessionRun
) throws -> [ExternalConnectorNmpEndpointRunResult] {
    if endpoints.count <= 1 || dryRunOverride == true {
        return endpoints.map { endpoint in
            runEndpoint(
                endpoint.element,
                dryRunOverride: dryRunOverride,
                executableOverrides: nmpExecutableOverrides(
                    for: endpoint.element.plan.connector,
                    preflight: preflight
                ),
                cancellation: cancellation,
                runSession: runSession
            )
        }
    }

    let group = DispatchGroup()
    let queue = DispatchQueue(label: "open-lola.nmp.endpoint-run", attributes: .concurrent)
    let store = NmpEndpointRunResultStore()
    for endpoint in endpoints {
        group.enter()
        let originalIndex = endpoint.offset
        let connectionEndpoint = endpoint.element
        let executableOverrides = nmpExecutableOverrides(for: connectionEndpoint.plan.connector, preflight: preflight)
        queue.async {
            defer { group.leave() }
            store.record(runEndpoint(
                connectionEndpoint,
                dryRunOverride: dryRunOverride,
                executableOverrides: executableOverrides,
                cancellation: cancellation,
                runSession: runSession
            ), at: originalIndex)
        }
    }
    group.wait()
    return try store.orderedResults(indexes: endpoints.map(\.offset))
}

private final class NmpEndpointRunResultStore: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [Int: ExternalConnectorNmpEndpointRunResult] = [:]

    func record(_ result: ExternalConnectorNmpEndpointRunResult, at index: Int) {
        lock.lock()
        defer { lock.unlock() }
        results[index] = result
    }

    func orderedResults(indexes: [Int]) throws -> [ExternalConnectorNmpEndpointRunResult] {
        lock.lock()
        defer { lock.unlock() }
        return try indexes.map { index in
            guard let result = results[index] else {
                throw ExternalConnectorSessionError.emptyField("results")
            }
            return result
        }
    }
}

struct ExternalConnectorNmpExecutableOverrides: Sendable {
    var ultraGridExecutable: String?
}

func nmpEndpointCommand(
    _ command: [String],
    dryRunOverride: Bool?,
    connector: ExternalConnectorKind,
    executableOverrides: ExternalConnectorNmpExecutableOverrides?
) -> [String] {
    var updated = command
    if let dryRunOverride {
        setNmpEndpointDryRun(dryRunOverride, in: &updated)
    }
    setNmpEndpointExecutableOverrides(
        connector: connector,
        executableOverrides: executableOverrides,
        command: &updated
    )
    return updated
}

func setNmpEndpointDryRun(_ dryRunOverride: Bool, in command: inout [String]) {
    setNmpEndpointOption("--dry-run", value: dryRunOverride ? "true" : "false", in: &command)
}

func setNmpEndpointExecutableOverrides(
    connector: ExternalConnectorKind,
    executableOverrides: ExternalConnectorNmpExecutableOverrides?,
    command: inout [String]
) {
    switch connector {
    case .jackTrip:
        setNmpEndpointJackTripExecutableOverrides(executableOverrides, in: &command)
    case .lola, .mvtpUltraGrid:
        break
    }
}

func setNmpEndpointJackTripExecutableOverrides(
    _ executableOverrides: ExternalConnectorNmpExecutableOverrides?,
    in command: inout [String]
) {
    if let ultraGridExecutable = executableOverrides?.ultraGridExecutable {
        setNmpEndpointOption("--video-executable", value: ultraGridExecutable, in: &command)
    }
}

func setNmpEndpointOption(_ option: String, value: String, in command: inout [String]) {
    if let index = command.firstIndex(of: option), index + 1 < command.count {
        command[index + 1] = value
    } else {
        command += [option, value]
    }
}

func nmpExecutableOverrides(
    for connector: ExternalConnectorKind,
    preflight: ExternalConnectorNmpPreflightReport?
) -> ExternalConnectorNmpExecutableOverrides? {
    guard let result = preflight?.results.first(where: { $0.connector == connector }),
          let report = result.report else {
        return nil
    }
    guard let ultraGridExecutable = nmpExecutableOverride(.ultraGrid, in: report) else {
        return nil
    }
    return ExternalConnectorNmpExecutableOverrides(ultraGridExecutable: ultraGridExecutable)
}

func nmpExecutableOverride(
    _ identity: ExternalConnectorExecutableIdentity,
    in report: ExternalConnectorExecutablePreflightReport
) -> String? {
    report.probes.first {
        $0.detectedIdentity == identity && $0.verdict == .pass
    }?.executable
}

func aggregateNmpEndpointRunVerdict(
    _ results: [ExternalConnectorNmpEndpointRunResult]
) -> MeasurementVerdict {
    if results.contains(where: \.failed) {
        return .fail
    }
    return .partial
}
