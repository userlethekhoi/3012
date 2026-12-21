import Combine
import CryptoKit
import Darwin
import Foundation
import ZIPFoundation

extension GitService {
    // MARK: - Clone GitHub Repository Directly on iOS (Supports Private & Public Repos via Redirect Sanitizer)
    public func cloneGitHubRepository(
        repoInput: String,
        into parentDocumentsURL: URL,
        branchOverride: String? = nil,
        progress: (@MainActor @Sendable (String) -> Void)? = nil
    ) async -> URL? {
        guard !isBusy else { return nil }
        guard let (owner, repo) = parseGitHubOwnerRepo(repoInput) else {
            statusBanner = L10n.tr("Nhập dạng owner/repo hoặc https://github.com/owner/repo", "Enter owner/repo or https://github.com/owner/repo")
            return nil
        }
        let fm = FileManager.default
        var destination = parentDocumentsURL.appendingPathComponent(repo, isDirectory: true)
        var suffix = 2
        while fm.fileExists(atPath: destination.path) {
            destination = parentDocumentsURL.appendingPathComponent("\(repo)-\(suffix)", isDirectory: true)
            suffix += 1
        }
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: temp) }
        let branch = branchOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        progress?("↓ \(owner)/\(repo)")
        isBusy = true
        defer { isBusy = false }
        statusBanner = L10n.tr("Đang tải repository \(owner)/\(repo) từ GitHub...", "Cloning {0}/{1} from GitHub...", values: [owner, repo])
        do {
            let (state, _) = try await NativeGit.shared.run(.clone("\(owner)/\(repo)", branch?.isEmpty == false ? branch : nil),
                                                          root: temp, token: resolvedGitHubToken)
            try Task.checkCancellation()
            try fm.moveItem(at: temp, to: destination)
            applyNative(state, root: destination)
            showGitSuccess("✓ \(owner)/\(repo) · \(state.branch)")
            return destination
        } catch {
            statusBanner = error.localizedDescription
            return nil
        }
    }
}
