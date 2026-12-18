import Foundation
import Combine
import UIKit
import JavaScriptCore
import Runestone

extension CodeIntelligenceService {
    // MARK: - Debounced Live Diagnostics & Symbol Extraction
    public func scheduleAnalysis(
        code: String,
        language: CodeLanguage,
        fileName: String,
        cursorLocation: Int,
        diagnosticsEnabled: Bool,
        sshService: SSHWorkspaceService?
    ) {
        symbolTask?.cancel()
        diagnosticsTask?.cancel()
        analysisGeneration &+= 1
        let gen = analysisGeneration

        symbolTask = Task { [weak self] () -> Void in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            let extracted = await Task.detached(priority: .utility) { () -> [DocumentSymbolItem] in
                Self.extractSymbols(from: code, language: language)
            }.value
            guard let self, !Task.isCancelled, self.analysisGeneration == gen else { return }
            self.symbols = extracted
            self.updateActiveBreadcrumb(cursorLocation: cursorLocation, in: code)
        }

        guard diagnosticsEnabled else {
            if !diagnostics.isEmpty { diagnostics = [] }
            return
        }

        diagnosticsTask = Task { [weak self] () -> Void in
            try? await Task.sleep(nanoseconds: 420_000_000)
            guard !Task.isCancelled else { return }

            var found = await Task.detached(priority: .utility) { () -> [EditorDiagnostic] in
                Self.runFastOfflineDiagnostics(code: code, language: language)
            }.value

            guard let self, !Task.isCancelled, self.analysisGeneration == gen else { return }

            if let ssh = sshService, ssh.isConnected,
               code.utf8.count <= 90_000,
               [.c, .cpp, .python, .rust, .php, .ruby, .shell].contains(language) {
                let isSensitiveRemoteTarget = await Task.detached(priority: .utility) { () -> Bool in
                    AgentContextSecretGuard.isSensitivePath(fileName)
                        || AIWebSearchCore.containsSecretLikeToken(code)
                        || !PreCommitSecretScanner.scanFile(
                            relativePath: fileName.isEmpty ? "buffer.\(language.defaultExtension)" : fileName,
                            content: code,
                            maxFindings: 1
                        ).isEmpty
                }.value
                guard !Task.isCancelled, self.analysisGeneration == gen else { return }
                if !isSensitiveRemoteTarget {
                    let remoteDiags = await EditorAnalysisEngine.runRemoteCompilerDiagnostics(
                        code: code,
                        language: language,
                        sshService: ssh
                    )
                    if !Task.isCancelled, self.analysisGeneration == gen, !remoteDiags.isEmpty {
                        found = remoteDiags
                    }
                }
            }

            guard !Task.isCancelled, self.analysisGeneration == gen else { return }
            self.diagnostics = found
        }
    }

    public func updateActiveBreadcrumb(cursorLocation: Int, in code: String) {
        guard !symbols.isEmpty else {
            activeBreadcrumbSymbol = nil
            return
        }
        let safeLoc = max(0, cursorLocation)
        var currentLine = 1
        var seen = 0
        for unit in code.utf16 {
            if seen >= safeLoc { break }
            if unit == 0x0A {
                currentLine += 1
            }
            seen += 1
        }

        var currentSym: String? = nil
        for sym in symbols where sym.line <= currentLine {
            currentSym = sym.name
        }
        activeBreadcrumbSymbol = currentSym
    }
}
