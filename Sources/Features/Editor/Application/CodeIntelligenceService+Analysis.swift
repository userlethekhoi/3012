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
        breadcrumbLine = nil

        symbolTask = Task { [weak self] () -> Void in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            let (extracted, initialLine) = await Task.detached(priority: .utility) {
                let symbols = Self.extractSymbols(from: code, language: language)
                let line = symbols.isEmpty ? 1 : code.utf16.prefix(max(0, cursorLocation)).reduce(1) {
                    $1 == 10 ? $0 + 1 : $0
                }
                return (symbols, line)
            }.value
            guard let self, !Task.isCancelled, self.analysisGeneration == gen else { return }
            self.symbols = extracted
            self.updateActiveBreadcrumb(line: self.breadcrumbLine ?? initialLine)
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
        updateActiveBreadcrumb(line: code.utf16.prefix(max(0, cursorLocation)).reduce(1) { $1 == 10 ? $0 + 1 : $0 })
    }

    func updateActiveBreadcrumb(line: Int) {
        breadcrumbLine = line
        let current = symbols.last(where: { $0.line <= line })?.name
        if activeBreadcrumbSymbol != current { activeBreadcrumbSymbol = current }
    }
}
