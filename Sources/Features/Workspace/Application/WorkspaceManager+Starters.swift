import CryptoKit
import Darwin
import Foundation
import SwiftUI

extension WorkspaceManager {
    // MARK: - 1-Tap Project Starter Templates
    @discardableResult
    public func scaffoldStarterTemplate(kind: ProjectStarterKind) -> URL {
        if baselineLoad != nil && openTabs.contains(where: { $0.isDirty }) {
            afterBaseline { [weak self] in _ = self?.scaffoldStarterTemplate(kind: kind) }
            return rootURL
        }
        guard saveAllTabs() else { return rootURL }
        let folderName = "\(kind.folderPrefix)_\(Int(Date().timeIntervalSince1970) % 10000)"
        let target = documentsDirectory.appendingPathComponent(folderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)

        let files: [String: String]
        switch kind {
        case .modernWebLanding:
            files = [
                "index.html": """
                <!DOCTYPE html>
                <html lang="vi">
                <head>
                  <meta charset="UTF-8" />
                  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
                  <title>\(folderName) - 3012 Live Web</title>
                  <link rel="stylesheet" href="styles.css" />
                </head>
                <body>
                  <main class="card">
                    <span class="tag">LIVE :5500</span>
                    <h1>\(folderName)</h1>
                    <p>Chỉnh sửa HTML/CSS/JS trong 3012 Mobile IDE và chia sẻ link ngay lập tức.</p>
                    <button id="actionBtn">Bấm thử tương tác</button>
                    <p id="statusText" class="muted"></p>
                  </main>
                  <script src="app.js"></script>
                </body>
                </html>
                """,
                "styles.css": """
                :root { color-scheme: dark; }
                * { box-sizing: border-box; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }
                body { margin: 0; min-height: 100vh; display: grid; place-items: center; background: #0f172a; color: #f8fafc; padding: 20px; }
                .card { max-width: 440px; width: 100%; background: #1e293b; border: 1px solid #334155; border-radius: 16px; padding: 24px; }
                .tag { display: inline-block; font-size: 11px; font-weight: 700; padding: 4px 10px; border-radius: 999px; background: #0284c7; color: #fff; }
                button { width: 100%; padding: 12px; border: 0; border-radius: 10px; background: #10b981; color: #052e16; font-weight: 700; font-size: 15px; cursor: pointer; }
                .muted { color: #94a3b8; font-size: 13px; min-height: 18px; }
                """,
                "app.js": """
                let clicks = 0;
                const btn = document.getElementById("actionBtn");
                const statusText = document.getElementById("statusText");
                if (btn && statusText) {
                  btn.addEventListener("click", () => {
                    clicks += 1;
                    statusText.textContent = `Đã tương tác ${clicks} lần lúc ${new Date().toLocaleTimeString()}`;
                    console.log("Interactive click:", clicks);
                  });
                }
                """
            ]
        case .cppCompetitive:
            files = [
                "main.cpp": """
                #include <bits/stdc++.h>
                using namespace std;

                int main() {
                    ios::sync_with_stdio(false);
                    cin.tie(nullptr);

                    int n;
                    if (!(cin >> n)) return 0;
                    vector<long long> a(n);
                    for (int i = 0; i < n; ++i) cin >> a[i];
                    sort(a.begin(), a.end());
                    for (int i = 0; i < n; ++i) {
                        if (i) cout << ' ';
                        cout << a[i];
                    }
                    cout << '\\n';
                    return 0;
                }
                """,
                "input.txt": "5\n42 7 19 88 3\n",
                "README.md": "# C++20 Competitive Programming\n\n- Bấm **Run** để chạy nhanh ~1-2s qua Smart Execution Router.\n- Dùng **Developer Tools -> CP Multi-Test Judge** để chấm nhiều test case tự động.\n"
            ]
        case .pythonAutomation:
            files = [
                "main.py": """
                import json
                from datetime import datetime

                def build_summary(items):
                    return {
                        "total": len(items),
                        "sum": sum(items),
                        "avg": round(sum(items) / max(1, len(items)), 2),
                        "timestamp": datetime.utcnow().isoformat() + "Z",
                    }

                if __name__ == "__main__":
                    sample = [12, 25, 38, 44, 51]
                    print(json.dumps(build_summary(sample), ensure_ascii=False, indent=2))
                """,
                "requirements.txt": "requests>=2.31.0\n",
                "README.md": "# Python Automation Starter\n\nChạy Python 3.12 ổn định trong 1 chạm không lỗi PID 1.\n"
            ]
        case .markdownDocs:
            files = [
                "README.md": """
                # Tài Liệu Hệ Thống & Sơ Đồ Mermaid

                ## Luồng Đồng Bộ 2 Chiều PC <-> Mobile
                ```mermaid
                sequenceDiagram
                    participant PC as VS Code / PC Folder
                    participant Relay as 3012-pc-sync (Wi-Fi / 4G)
                    participant App as 3012 iOS IDE
                    PC->>Relay: Save file (fs.watch)
                    Relay->>App: WebSocket JSON upsert
                    App-->>PC: Auto-Save Patch (2-Way)
                ```
                """,
                "NOTES.md": "# Ghi chú nhanh\n\n- Bấm nút Preview khi đang mở `.md` để render đầy đủ Markdown & Mermaid.\n"
            ]
        }

        for (rel, body) in files {
            let fileURL = target.appendingPathComponent(rel)
            try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? body.write(to: fileURL, atomically: true, encoding: .utf8)
        }
        switchWorkspaceFolder(to: target)
        return target
    }

    public func endAgentCheckpoint() {
        isApplyingAgentCheckpoint = false
        let pending = deferredAgentMutations
        deferredAgentMutations.removeAll()
        for mutation in pending { mutation() }
        scheduleEditorSession()
    }

    func finishCheckpointMutation(_ changes: [ProjectFileChange], restoring: Bool) {
        reloadOpenTabsFromDisk()
        for change in changes {
            guard let url = try? ProjectFileAccess.target(change.path, root: rootURL) else { continue }
            let content = restoring ? change.before : change.after
            do {
                if let content {
                    try syncFileChangeBackToExternalMirror(localFileURL: url, content: content)
                    onWorkspaceMutation?(.upsertFile(relativePath: change.path, content: content))
                    onAnyTabSavedWithURL?(url, content)
                } else {
                        onWorkspaceMutation?(.deleteItem(relativePath: change.path, isDirectory: false))
                }
            } catch { reportSaveError(error, at: url) }
        }
        reloadTree()
        if let change = changes.first(where: { (restoring ? $0.before : $0.after) != nil }),
           let url = try? ProjectFileAccess.target(change.path, root: rootURL) { openFile(at: url) }
        onFileSavedOrChanged?()
    }

    public func reloadTabFromDisk(at url: URL) {
        let targetCanon = Self.canonicalPath(url)
        guard let tabIdx = openTabs.firstIndex(where: { Self.canonicalPath($0.fileURL) == targetCanon }) else {
            return
        }
        let tabID = openTabs[tabIdx].id
        pendingAutoSaves[tabID]?.cancel()
        pendingAutoSaves[tabID] = nil
        saveTickets[tabID] = nil

        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let ext = url.pathExtension.lowercased()
        guard !openTabs[tabIdx].isBinaryPreview, !isArchiveOrBinaryExtension(ext) else { return }
        var st = Darwin.stat()
        guard Darwin.lstat(url.path, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
            return
        }

        if st.st_size > Int64(Self.maxEditableFileBytes) {
            let preview = readLargeFilePreview(from: url, byteLimit: 256 * 1024, totalBytes: Int(st.st_size))
            openTabs[tabIdx].isReadOnlyLargeFile = true
            openTabs[tabIdx].content = preview
            openTabs[tabIdx].savedContent = preview
            openTabs[tabIdx].isRecoveredDraft = false
            openTabs[tabIdx].requiresDiskReview = false
            openTabs[tabIdx].selectedRangeLocation = min(openTabs[tabIdx].selectedRangeLocation, (preview as NSString).length)
            openTabs[tabIdx].selectedRangeLength = 0
            return
        }

        guard let reloaded = readTextWithEncodingFallback(from: url) else { return }
        openTabs[tabIdx].isReadOnlyLargeFile = false
        openTabs[tabIdx].content = reloaded
        openTabs[tabIdx].savedContent = reloaded
        openTabs[tabIdx].isRecoveredDraft = false
        openTabs[tabIdx].requiresDiskReview = false
        openTabs[tabIdx].selectedRangeLocation = min(
            openTabs[tabIdx].selectedRangeLocation,
            (reloaded as NSString).length
        )
        openTabs[tabIdx].selectedRangeLength = 0
        updateSingleFileStatus(for: openTabs[tabIdx].fileURL, liveContent: reloaded)
    }

    public func reloadOpenTabsFromDisk() {
        let fm = FileManager.default
        var removedIDs: [URL] = []
        for i in openTabs.indices {
            let url = openTabs[i].fileURL
            if !fm.fileExists(atPath: url.path) {
                if !openTabs[i].isDirty {
                    removedIDs.append(openTabs[i].id)
                }
                continue
            }
            guard !openTabs[i].isDirty else { continue }
            let ext = url.pathExtension.lowercased()
            guard !openTabs[i].isBinaryPreview, !isArchiveOrBinaryExtension(ext) else { continue }
            var st = Darwin.stat()
            guard Darwin.lstat(url.path, &st) == 0,
                  (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
                continue
            }
            if st.st_size > Int64(Self.maxEditableFileBytes) {
                let preview = readLargeFilePreview(from: url, byteLimit: 256 * 1024, totalBytes: Int(st.st_size))
                openTabs[i].isReadOnlyLargeFile = true
                openTabs[i].content = preview
                openTabs[i].savedContent = preview
                openTabs[i].isRecoveredDraft = false
                openTabs[i].requiresDiskReview = false
                openTabs[i].selectedRangeLocation = min(openTabs[i].selectedRangeLocation, (preview as NSString).length)
                openTabs[i].selectedRangeLength = 0
                continue
            }
            guard let text = readTextWithEncodingFallback(from: url) else { continue }
            let clampedLoc = min(openTabs[i].selectedRangeLocation, (text as NSString).length)
            openTabs[i].isReadOnlyLargeFile = false
            openTabs[i].content = text
            openTabs[i].savedContent = text
            openTabs[i].isRecoveredDraft = false
            openTabs[i].requiresDiskReview = false
            openTabs[i].selectedRangeLocation = clampedLoc
            openTabs[i].selectedRangeLength = 0
        }
        if !removedIDs.isEmpty {
            let removedSet = Set(removedIDs)
            openTabs.removeAll { removedSet.contains($0.id) }
            if let active = activeTabID, removedSet.contains(active) {
                activeTabID = openTabs.first?.id
            }
        }
        recomputeAllFileStatuses()
    }

    public func clearDeletedGhostEntry(relativePath: String) {
        prepareBaselineForMutation()
        if deletedGhostContents.removeValue(forKey: relativePath) != nil {
            saveDeletedGhostsMeta()
            recomputeAllFileStatuses()
        }
    }
}
