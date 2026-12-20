import Foundation
#if canImport(UIKit)
import UIKit
import UniformTypeIdentifiers
#endif

@MainActor
public final class LocalMountedFolderStore: NSObject {
    private static let defaultsKey = "app3012.terminal.mountedFolders.v1"

    public private(set) var records: [LocalMountedFolderRecord] = []
    private var activeURLsByID: [String: URL] = [:]
    private var securityScopedIDs: Set<String> = []

    public override init() {
        super.init()
        loadPersistedMounts()
    }

    public func resolvedURL(for id: String) -> URL? {
        activeURLsByID[id]
    }

    public func resolvedURLMap() -> [String: URL] {
        activeURLsByID
    }

    public func allowedRootURLs(workspaceRoot: URL) -> [URL] {
        var urls: [URL] = [workspaceRoot.standardizedFileURL]
        for rec in records {
            if let url = activeURLsByID[rec.id] {
                urls.append(url.standardizedFileURL)
            }
        }
        return urls
    }

    public func allowedRootPaths(workspaceRoot: URL) -> [String] {
        var paths: [String] = []
        var seen: Set<String> = []
        for url in allowedRootURLs(workspaceRoot: workspaceRoot) {
            let raw = TerminalFileStore.normalizeLexicalPath(url)
            let canon = WorkspaceManager.canonicalPath(url)
            for p in [raw, canon] where !p.isEmpty && seen.insert(p).inserted {
                paths.append(p)
            }
        }
        return paths
    }

    public func resolveAlias(_ rawToken: String) -> URL? {
        LocalUnixShellCore.resolveMountedAlias(rawToken, mounts: records, resolvedPaths: activeURLsByID)
    }

    public func containingMount(for url: URL, allowRoot: Bool) -> LocalMountedFolderRecord? {
        let rawTarget = TerminalFileStore.normalizeLexicalPath(url)
        let canonTarget = WorkspaceManager.canonicalPath(url)

        for rec in records {
            guard let rootURL = activeURLsByID[rec.id] else { continue }
            let rawRoot = TerminalFileStore.normalizeLexicalPath(rootURL)
            let canonRoot = WorkspaceManager.canonicalPath(rootURL)
            let rawPrefix = rawRoot.hasSuffix("/") ? rawRoot : (rawRoot + "/")
            let canonPrefix = canonRoot.hasSuffix("/") ? canonRoot : (canonRoot + "/")

            let relativePart: String
            let chainBase: URL
            if rawTarget == rawRoot {
                guard allowRoot else { continue }
                relativePart = ""
                chainBase = rootURL
            } else if rawTarget.hasPrefix(rawPrefix) {
                relativePart = String(rawTarget.dropFirst(rawPrefix.count))
                chainBase = rootURL
            } else if rawTarget == canonRoot {
                guard allowRoot else { continue }
                relativePart = ""
                chainBase = URL(fileURLWithPath: canonRoot)
            } else if rawTarget.hasPrefix(canonPrefix) {
                relativePart = String(rawTarget.dropFirst(canonPrefix.count))
                chainBase = URL(fileURLWithPath: canonRoot)
            } else {
                continue
            }

            if !relativePart.isEmpty && TerminalFileStore.hasSymlinkInChain(relativePath: relativePart, under: chainBase) {
                continue
            }

            if canonTarget == canonRoot {
                if allowRoot { return rec }
                continue
            }
            if canonTarget.hasPrefix(canonPrefix) {
                return rec
            }
        }
        return nil
    }

    @discardableResult
    public func mountFolder(url: URL, customAlias: String? = nil) throws -> LocalMountedFolderRecord {
        let didStart = url.startAccessingSecurityScopedResource()
        let standardized = url.standardizedFileURL
        let canonTarget = WorkspaceManager.canonicalPath(standardized)

        // Reuse existing mount if the same canonical folder is already mounted
        if let existing = records.first(where: { rec in
            guard let existingURL = activeURLsByID[rec.id] else { return false }
            return WorkspaceManager.canonicalPath(existingURL) == canonTarget
        }) {
            if didStart && !securityScopedIDs.contains(existing.id) {
                securityScopedIDs.insert(existing.id)
            } else if didStart {
                url.stopAccessingSecurityScopedResource()
            }
            return existing
        }

        let bookmarkData: Data
        do {
            bookmarkData = try standardized.bookmarkData(
                options: .minimalBookmark,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            if didStart {
                url.stopAccessingSecurityScopedResource()
            }
            throw error
        }

        let existingAliases = Set(records.map(\.alias))
        let preferredName = (customAlias?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? customAlias!
            : standardized.lastPathComponent
        let alias = LocalUnixShellCore.sanitizeMountAlias(preferredName, existingAliases: existingAliases)

        let record = LocalMountedFolderRecord(
            alias: alias,
            displayName: standardized.lastPathComponent,
            lastKnownPath: standardized.path,
            bookmarkData: bookmarkData
        )
        records.append(record)
        activeURLsByID[record.id] = standardized
        if didStart {
            securityScopedIDs.insert(record.id)
        }
        persistMounts()
        return record
    }

    @discardableResult
    public func unmount(aliasOrPath: String) -> LocalMountedFolderRecord? {
        let cleaned = aliasOrPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let strippedAlias = cleaned.hasPrefix("@") ? String(cleaned.dropFirst()) : cleaned

        guard let index = records.firstIndex(where: { rec in
            rec.alias.caseInsensitiveCompare(strippedAlias) == .orderedSame
                || rec.lastKnownPath == cleaned
                || activeURLsByID[rec.id]?.path == cleaned
        }) else {
            return nil
        }

        let removed = records.remove(at: index)
        if securityScopedIDs.remove(removed.id) != nil, let activeURL = activeURLsByID[removed.id] {
            activeURL.stopAccessingSecurityScopedResource()
        }
        activeURLsByID.removeValue(forKey: removed.id)
        persistMounts()
        return removed
    }

    public func releaseAllSecurityScopedAccess() {
        for id in securityScopedIDs {
            activeURLsByID[id]?.stopAccessingSecurityScopedResource()
        }
        securityScopedIDs.removeAll()
    }

    private func loadPersistedMounts() {
        guard let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
              let saved = try? JSONDecoder().decode([LocalMountedFolderRecord].self, from: data) else {
            return
        }

        var loaded: [LocalMountedFolderRecord] = []
        var mutated = false

        for rec in saved {
            var isStale = false
            guard let resolved = try? URL(
                resolvingBookmarkData: rec.bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) else {
                mutated = true
                continue
            }

            let didStart = resolved.startAccessingSecurityScopedResource()
            let standardized = resolved.standardizedFileURL
            var updatedRecord = rec
            if isStale, let refreshed = try? standardized.bookmarkData(
                options: .minimalBookmark,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ) {
                updatedRecord = LocalMountedFolderRecord(
                    id: rec.id,
                    alias: rec.alias,
                    displayName: standardized.lastPathComponent,
                    lastKnownPath: standardized.path,
                    bookmarkData: refreshed,
                    mountedAt: rec.mountedAt
                )
                mutated = true
            }

            loaded.append(updatedRecord)
            activeURLsByID[updatedRecord.id] = standardized
            if didStart {
                securityScopedIDs.insert(updatedRecord.id)
            }
        }

        records = loaded
        if mutated {
            persistMounts()
        }
    }

    private func persistMounts() {
        if let encoded = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(encoded, forKey: Self.defaultsKey)
        }
    }

    #if canImport(UIKit)
    private var pendingURLContinuation: CheckedContinuation<URL?, Never>?

    public func presentFolderPickerAndMount(customAlias: String? = nil) async -> LocalMountedFolderRecord? {
        guard pendingURLContinuation == nil else { return nil }
        guard let presenter = Self.topMostViewController() else { return nil }

        let pickedURL: URL? = await withCheckedContinuation { continuation in
            self.pendingURLContinuation = continuation
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
            picker.allowsMultipleSelection = false
            picker.delegate = self
            picker.presentationController?.delegate = self
            presenter.present(picker, animated: true)
        }

        guard let url = pickedURL else { return nil }
        return try? mountFolder(url: url, customAlias: customAlias)
    }

    private func completePicker(with url: URL?) {
        let cont = pendingURLContinuation
        pendingURLContinuation = nil
        cont?.resume(returning: url)
    }

    private static func topMostViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let keyWindow = scenes
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? scenes.flatMap(\.windows).first
        var top = keyWindow?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
    #endif
}

#if canImport(UIKit)
extension LocalMountedFolderStore: UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    nonisolated public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let first = urls.first
        Task { @MainActor [weak self] in
            self?.completePicker(with: first)
        }
    }

    nonisolated public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        Task { @MainActor [weak self] in
            self?.completePicker(with: nil)
        }
    }

    nonisolated public func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        Task { @MainActor [weak self] in
            self?.completePicker(with: nil)
        }
    }
}
#endif
