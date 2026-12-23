// Reads the files the open-source release preflight judges; whatever cannot be read as expected blocks it.
import Darwin
import Foundation
import OpenLolaEvidenceModels

let releaseBoundaryPolicyPath = "tools/release-boundary-policy.txt"

/// The policy rules without which internal material could reach a release candidate.
let releaseInternalExclusions = ["archive/**", "private/**", "reverse-engineering/**", "internal/**"]

/// One repository file. `contents` is empty unless the file could be used.
struct ReleaseSourceFile {
    var path: String
    var exists: Bool
    var contents: String
    /// Why the file cannot be used.
    var problem: String?

    /// A usable file is a readable UTF-8 text file with content that lies inside the repository.
    static func read(_ path: String, repositoryRoot: URL) -> ReleaseSourceFile {
        func unusable(_ reason: String, exists: Bool = true) -> ReleaseSourceFile {
            ReleaseSourceFile(path: path, exists: exists, contents: "", problem: "Cannot use \(path): \(reason).")
        }
        guard let root = resolvedPath(repositoryRoot.path) else {
            return unusable("the repository root cannot be resolved", exists: false)
        }
        guard let resolved = resolvedPath(repositoryRoot.appendingPathComponent(path).path) else {
            return unusable("it was not found", exists: false)
        }
        guard resolved.hasPrefix(root + "/") else {
            return unusable("it resolves to a place outside the repository")
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: resolved)
        guard attributes?[.type] as? FileAttributeType == .typeRegular else {
            return unusable("it is not a regular file")
        }
        do {
            let contents = try String(contentsOfFile: resolved, encoding: .utf8)
            guard !contents.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return unusable("it is empty")
            }
            return ReleaseSourceFile(path: path, exists: true, contents: contents, problem: nil)
        } catch {
            return unusable(error.localizedDescription)
        }
    }

    private static func resolvedPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

struct ReleaseReadinessInputs {
    var license: ReleaseSourceFile
    var legalOverview: ReleaseSourceFile
    var notices: ReleaseSourceFile
    var releaseManifest: ReleaseSourceFile
    var boundaryPolicy: ReleaseSourceFile
    var packageManifest: ReleaseSourceFile

    init(repositoryRoot: URL) {
        func read(_ path: String) -> ReleaseSourceFile {
            ReleaseSourceFile.read(path, repositoryRoot: repositoryRoot)
        }
        license = read("LICENSE")
        legalOverview = read("LEGAL.md")
        notices = read("THIRD_PARTY_NOTICES.md")
        releaseManifest = read("docs/release-manifest.md")
        boundaryPolicy = read(releaseBoundaryPolicyPath)
        packageManifest = read("Package.swift")
    }
}

func containsReleaseDraftMarker(_ text: String) -> Bool {
    let normalized = text.lowercased()
    return [
        "placeholder",
        "pending",
        "not final",
        "not selected",
        "deferred",
        "not confirmed",
        "missing",
        "reviewer decisions pending",
        "signoff pending",
        "verdict: partial",
        PlaceholderDetection.manualEvidenceToken
    ].contains { normalized.contains($0) }
}

/// The rules of the policy's `[documented-release-exclusion]` section.
func releaseDocumentedExclusions(_ policy: String) -> [String] {
    let lines = policy.components(separatedBy: .newlines)
    guard let start = lines.firstIndex(of: "[documented-release-exclusion]") else { return [] }
    return lines[lines.index(after: start)...]
        .prefix { !$0.hasPrefix("[") }
        .filter { !$0.isEmpty && !$0.hasPrefix("#") }
}

/// A line `Sign-off <role>: Name, YYYY-MM-DD` that starts in the first column of running text.
func releaseManifestHasSignoff(_ manifest: String, role: String) -> Bool {
    let prefix = "Sign-off \(role): "
    return releaseRunningTextLines(manifest).contains { line in
        guard line.hasPrefix(prefix) else { return false }
        let parts = line.dropFirst(prefix.count).components(separatedBy: ", ")
        guard parts.count >= 2, let date = parts.last else { return false }
        let name = parts.dropLast().joined(separator: ", ")
        return name.contains(where: \.isLetter)
            && !name.contains("<") && !name.contains(">")
            && !containsReleaseDraftMarker(name)
            && isCalendarDate(date.trimmingCharacters(in: .whitespaces))
    }
}

/// Exactly one verdict line in the whole file, and that one reads `VERDICT: PASS` as running text.
func releaseManifestIsApproved(_ manifest: String) -> Bool {
    let verdictLines = manifest.components(separatedBy: .newlines).filter {
        $0.trimmingCharacters(in: .whitespaces).uppercased().hasPrefix("VERDICT:")
    }
    return verdictLines.count == 1
        && releaseRunningTextLines(manifest).contains {
            $0.hasPrefix("VERDICT: ") && $0.trimmingCharacters(in: .whitespaces) == "VERDICT: PASS"
        }
}

/// The lines outside code fences and HTML comments, so that an example never counts.
private func releaseRunningTextLines(_ text: String) -> [String] {
    var fence: String?
    var inComment = false
    return text.components(separatedBy: .newlines).filter { line in
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if inComment {
            inComment = !line.contains("-->")
            return false
        }
        if let open = fence {
            if trimmed.hasPrefix(open) { fence = nil }
            return false
        }
        if let marker = trimmed.first, marker == "`" || marker == "~" {
            let run = String(trimmed.prefix { $0 == marker })
            if run.count >= 3 {
                fence = run
                return false
            }
        }
        if let start = line.range(of: "<!--") {
            inComment = !line[start.upperBound...].contains("-->")
            return false
        }
        return true
    }
}

private func isCalendarDate(_ text: String) -> Bool {
    let parts = text.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.map(\.count) == [4, 2, 2],
          let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
        return false
    }
    return DateComponents(calendar: Calendar(identifier: .gregorian), year: year, month: month, day: day)
        .isValidDate
}
