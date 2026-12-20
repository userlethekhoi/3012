import Foundation
import Combine
import UIKit
import JavaScriptCore
import Runestone

// MARK: - 4. Smart Code Intelligence Service
@MainActor
public final class CodeIntelligenceService: ObservableObject {
    @Published public var completions: [CompletionCandidate] = []
    @Published public var activeSignatureHint: String? = nil
    @Published public var diagnostics: [EditorDiagnostic] = []
    @Published public var symbols: [DocumentSymbolItem] = []
    @Published public var activeBreadcrumbSymbol: String? = nil

    var diagnosticsTask: Task<Void, Never>?
    var symbolTask: Task<Void, Never>?
    var breadcrumbLine: Int?
    var analysisGeneration: Int = 0
    var workspaceSymbols: [WorkspaceIndexedSymbol] = []
    var workspaceIndexTask: Task<Void, Never>?
    var workspaceIndexGeneration = 0
    var recentAcceptedLabels: [String] = []

    nonisolated public static func extractSymbols(from code: String, language: CodeLanguage) -> [DocumentSymbolItem] {
        EditorAnalysisEngine.extractSymbols(from: code, language: language)
    }

    nonisolated public static func runFastOfflineDiagnostics(code: String, language: CodeLanguage) -> [EditorDiagnostic] {
        EditorAnalysisEngine.runFastOfflineDiagnostics(code: code, language: language)
    }

    public init() {}

    public var errorCount: Int {
        diagnostics.filter { $0.severity == .error }.count
    }

    public var warningCount: Int {
        diagnostics.filter { $0.severity == .warning }.count
    }

    public func recordAcceptedCompletion(_ label: String) {
        recentAcceptedLabels.removeAll { $0 == label }
        recentAcceptedLabels.insert(label, at: 0)
        if recentAcceptedLabels.count > 30 {
            recentAcceptedLabels.removeLast()
        }
    }

    public func makeRunestoneHighlightedRanges(enabled: Bool) -> [HighlightedRange] {
        guard enabled, !diagnostics.isEmpty else { return [] }
        return diagnostics.compactMap { diag in
            guard diag.range.length > 0 else { return nil }
            let tint: UIColor = (diag.severity == .error)
                ? UIColor.systemRed.withAlphaComponent(0.28)
                : UIColor.systemOrange.withAlphaComponent(0.22)
            return HighlightedRange(
                id: diag.id,
                range: diag.range,
                color: tint,
                cornerRadius: 3
            )
        }
    }
}
