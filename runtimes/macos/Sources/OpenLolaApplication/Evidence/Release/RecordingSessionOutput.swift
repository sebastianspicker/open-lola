import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Writes a take through a staging folder and decides which existing output folder may be replaced, so recorded media is never lost.
import CryptoKit
import Foundation

struct RecordingSessionArtifactPayload: Sendable {
    var kind: RecordingArtifactKind
    var relativePath: String
    var data: Data
}

struct RecordingSessionArtifactWriteResult: Sendable {
    /// `rootDirectory` names the folder that was really written, which is a new sibling when the requested one was refused.
    var manifest: RecordingArtifactManifest
    var writerPressure: RecordingWriterPressureMetrics
}

/// The take did not reach its folder. Nothing that was written is removed; the paths say where it is.
public struct RecordingTakeKeptError: Error, Equatable, Sendable, CustomStringConvertible {
    /// Holds the whole take; nil when it could not be written completely anywhere.
    public var completePath: String?
    public var partialPaths: [String]
    public var cause: String

    public var description: String {
        var parts = ["writing the take failed: \(cause)."]
        if let completePath {
            parts.append("The whole take is in \(completePath); move it to a place of your own.")
        }
        if !partialPaths.isEmpty {
            parts.append("An incomplete copy is in \(partialPaths.joined(separator: " and ")).")
        }
        return parts.joined(separator: " ")
    }
}

// MARK: - What may be replaced

struct RecordingOutputEntry: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case file
        case directory
        case symbolicLink
        case other
        case unreadable
    }

    var relativePath: String
    var kind: Kind
}

enum RecordingOutputRefusal: Equatable, Sendable {
    case holdsRecording
    case foreignContent
}

private let recordingOutputDirectories: Set<String> = ["audio", "logs", "reports", "video"]
private let recordingOutputFiles = Set(["manifest.json", "logs/gaps.jsonl", "reports/metrics.json", ".DS_Store"]
    + recordingOutputDirectories.map { "\($0)/.DS_Store" })
private let recordingOutputMediaFiles: Set<String> = ["audio/input.pcm", "video/frames.raw", "video/frames.index.jsonl"]
private let recordingOutputSchema = "open-lola-recording-session-artifacts"

/// An existing folder may be replaced only when it is empty, or when every entry is exactly one the writer
/// creates without media (or `.DS_Store`) and its manifest has the writer's schema.
func recordingOutputRefusal(entries: [RecordingOutputEntry], manifestSchema: String?) -> RecordingOutputRefusal? {
    guard !entries.isEmpty else {
        return nil
    }
    if entries.contains(where: { recordingOutputMediaFiles.contains($0.relativePath) }) {
        return .holdsRecording
    }
    let onlyOwn = entries.allSatisfy { entry in
        switch entry.kind {
        case .file: recordingOutputFiles.contains(entry.relativePath)
        case .directory: recordingOutputDirectories.contains(entry.relativePath)
        case .symbolicLink, .other, .unreadable: false
        }
    }
    let hasManifest = entries.contains(RecordingOutputEntry(relativePath: "manifest.json", kind: .file))
    return onlyOwn && hasManifest && manifestSchema == recordingOutputSchema ? nil : .foreignContent
}

/// Lists a folder without following symbolic links; only the writer's own subfolders are entered.
private func recordingOutputEntries(at directory: URL, prefix: String = "") -> [RecordingOutputEntry] {
    let fileManager = FileManager.default
    guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else {
        return [RecordingOutputEntry(relativePath: prefix, kind: .unreadable)]
    }
    return names.flatMap { name -> [RecordingOutputEntry] in
        let url = directory.appendingPathComponent(name)
        let relativePath = prefix + name
        let kind: RecordingOutputEntry.Kind
        switch (try? fileManager.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType {
        case .typeRegular?: kind = .file
        case .typeDirectory?: kind = .directory
        case .typeSymbolicLink?: kind = .symbolicLink
        case nil: kind = .unreadable
        default: kind = .other
        }
        let entry = RecordingOutputEntry(relativePath: relativePath, kind: kind)
        guard kind == .directory, recordingOutputDirectories.contains(relativePath) else {
            return [entry]
        }
        return [entry] + recordingOutputEntries(at: url, prefix: relativePath + "/")
    }
}

private struct RecordingOutputManifestSchema: Decodable {
    let schema: String
}

/// Attributes of the item itself, never of a link's target; nil when there is none.
private func recordingItemAttributes(at url: URL) -> [FileAttributeKey: Any]? {
    try? FileManager.default.attributesOfItem(atPath: url.path)
}

func requireReplaceableRecordingOutput(at outputURL: URL) throws {
    guard let attributes = recordingItemAttributes(at: outputURL) else {
        return
    }
    // A mount point cannot be swapped for the staging folder, which lies beside it. The parent may be a
    // link to the folder that holds the output, so "/." reads what it leads to.
    let parent = try? FileManager.default.attributesOfItem(atPath: outputURL.deletingLastPathComponent().path + "/.")
    guard attributes[.type] as? FileAttributeType == .typeDirectory,
          attributes[.systemNumber] as? Int == parent?[.systemNumber] as? Int else {
        throw RecordingSessionRunConfigurationError.unsafeOutputDirectory(outputURL.path)
    }
    let entries = recordingOutputEntries(at: outputURL)
    var schema: String?
    if entries.contains(RecordingOutputEntry(relativePath: "manifest.json", kind: .file)) {
        let manifestPath = outputURL.appendingPathComponent("manifest.json").path
        schema = (try? BoundedFileReader.data(atPath: manifestPath, maxBytes: 64 * 1024))
            .flatMap { try? JSONDecoder().decode(RecordingOutputManifestSchema.self, from: $0) }?.schema
    }
    switch recordingOutputRefusal(entries: entries, manifestSchema: schema) {
    case nil: return
    case .holdsRecording: throw RecordingSessionRunConfigurationError.outputDirectoryHoldsRecording(outputURL.path)
    case .foreignContent: throw RecordingSessionRunConfigurationError.unsafeOutputDirectory(outputURL.path)
    }
}

// MARK: - Writing

/// For use before a take: the target may be written, and the folder that will hold it accepts new entries.
func requireWritableRecordingOutput(at outputURL: URL) throws {
    try requireReplaceableRecordingOutput(at: outputURL)
    var parent = outputURL.standardizedFileURL.deletingLastPathComponent()
    // Missing parents are created later, so the nearest existing one counts.
    while parent.path != "/", !FileManager.default.fileExists(atPath: parent.path) {
        parent = parent.deletingLastPathComponent()
    }
    guard FileManager.default.isWritableFile(atPath: parent.path) else {
        throw RecordingSessionRunConfigurationError.outputDirectoryNotWritable(outputURL.path)
    }
}

/// Writes the artifacts to a staging folder and puts it in the place of the target. A take is written in any case:
/// beside a target that is refused by now, or to `rescueDirectory` when the target's volume is full or gone.
/// `beforeCommit` runs after the staging folder is complete, so tests can change the target in between.
func writeRecordingSessionArtifacts(
    outputDirectory: String,
    artifacts: [RecordingSessionArtifactPayload],
    now: Date = Date(),
    rescueDirectory: URL = FileManager.default.temporaryDirectory,
    beforeCommit: () throws -> Void = {}
) throws -> RecordingSessionArtifactWriteResult {
    let mediaKinds: Set<RecordingArtifactKind> = [.audioPcm, .videoFrames, .videoFrameIndex]
    let holdsMedia = artifacts.contains { mediaKinds.contains($0.kind) }
    let outputURL = URL(fileURLWithPath: outputDirectory, isDirectory: true)
    if !holdsMedia {
        try requireReplaceableRecordingOutput(at: outputURL)
    }
    // Beside the target, so that the commit is a rename on one volume.
    let stagingURL = outputURL.deletingLastPathComponent().appendingPathComponent(
        ".\(outputURL.lastPathComponent).staging-\(UUID().uuidString)",
        isDirectory: true
    )
    var isStagingComplete = false
    let entries: [RecordingArtifactEntry]
    let writtenURL: URL
    do {
        entries = try writeRecordingArtifacts(artifacts, into: stagingURL)
        isStagingComplete = true
        try beforeCommit()
        writtenURL = try commitRecordingOutput(stagingURL: stagingURL, outputURL: outputURL, now: now)
    } catch {
        guard holdsMedia else {
            try? FileManager.default.removeItem(at: stagingURL)
            throw error
        }
        // The volume may have gone after the last file was written.
        throw isStagingComplete && recordingItemAttributes(at: stagingURL) != nil
            ? RecordingTakeKeptError(completePath: stagingURL.path, partialPaths: [], cause: error.localizedDescription)
            : rescueRecordingTake(artifacts, stagingURL: stagingURL, rescueDirectory: rescueDirectory, cause: error)
    }

    return RecordingSessionArtifactWriteResult(
        manifest: RecordingArtifactManifest(
            rootDirectory: writtenURL == outputURL ? outputDirectory : writtenURL.path,
            includesConfigurationMetadata: true,
            includesVerdictMetadata: false,
            entries: entries
        ),
        // Files are written one after another once capture ends, so nothing queues, drops or stalls.
        writerPressure: RecordingWriterPressureMetrics(
            simulatedSlowWriter: false,
            producedChunkCount: entries.count,
            writtenChunkCount: entries.count,
            droppedChunkCount: 0,
            gapMarkerCount: 0,
            maxQueuedChunks: 0,
            writerStallCount: 0
        )
    )
}

/// The take exists only in memory now, so it is written once more to another place.
private func rescueRecordingTake(
    _ artifacts: [RecordingSessionArtifactPayload],
    stagingURL: URL,
    rescueDirectory: URL,
    cause: Error
) -> RecordingTakeKeptError {
    let rescueURL = rescueDirectory.appendingPathComponent("open-lola-take-\(UUID().uuidString)", isDirectory: true)
    let isRescued = (try? writeRecordingArtifacts(artifacts, into: rescueURL)) != nil
    let partial = (isRescued ? [stagingURL] : [stagingURL, rescueURL]).filter { recordingItemAttributes(at: $0) != nil }
    return RecordingTakeKeptError(
        completePath: isRescued ? rescueURL.path : nil,
        partialPaths: partial.map(\.path),
        cause: cause.localizedDescription
    )
}

private func writeRecordingArtifacts(
    _ artifacts: [RecordingSessionArtifactPayload],
    into directory: URL
) throws -> [RecordingArtifactEntry] {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return try artifacts.map { try writeRecordingArtifact($0, into: directory) }
}

private func writeRecordingArtifact(
    _ artifact: RecordingSessionArtifactPayload,
    into stagingURL: URL
) throws -> RecordingArtifactEntry {
    let artifactURL = stagingURL.appendingPathComponent(artifact.relativePath)
    try FileManager.default.createDirectory(at: artifactURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try artifact.data.write(to: artifactURL)
    return RecordingArtifactEntry(
        kind: artifact.kind,
        relativePath: artifact.relativePath,
        byteCount: artifact.data.count,
        checksum: recordingSessionChecksum(artifact.data)
    )
}

/// Checks the target again directly before replacing it; a refused target is left alone and the take goes beside it.
private func commitRecordingOutput(stagingURL: URL, outputURL: URL, now: Date) throws -> URL {
    let fileManager = FileManager.default
    do {
        try requireReplaceableRecordingOutput(at: outputURL)
    } catch is RecordingSessionRunConfigurationError {
        let sibling = freeRecordingSiblingURL(of: outputURL, now: now)
        // A move never overwrites an existing item.
        try fileManager.moveItem(at: stagingURL, to: sibling)
        return sibling
    }
    if recordingItemAttributes(at: outputURL) != nil {
        // The old folder goes away only after the new one is in place.
        _ = try fileManager.replaceItemAt(outputURL, withItemAt: stagingURL)
    } else {
        try fileManager.moveItem(at: stagingURL, to: outputURL)
    }
    return outputURL
}

private func freeRecordingSiblingURL(of outputURL: URL, now: Date) -> URL {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    let name = "\(outputURL.lastPathComponent)-\(formatter.string(from: now))"
    let parent = outputURL.deletingLastPathComponent()
    var sibling = parent.appendingPathComponent(name, isDirectory: true)
    var number = 1
    while recordingItemAttributes(at: sibling) != nil {
        number += 1
        sibling = parent.appendingPathComponent("\(name)-\(number)", isDirectory: true)
    }
    return sibling
}

func recordingSessionChecksum(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
