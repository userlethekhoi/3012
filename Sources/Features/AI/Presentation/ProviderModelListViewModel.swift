import Combine
import Foundation

@MainActor
final class ProviderModelListViewModel: ObservableObject {
    @Published var modelSearch = ""
    @Published var showAllModels = false

    func visibleModels(_ profile: AIProviderProfile) -> [AIModelInfo] {
        let base: [AIModelInfo]
        if showAllModels {
            base = profile.cachedModels.sorted { AIModelRanker.isNewer($0, than: $1) }
        } else {
            base = AIModelRanker.rankedCandidates(
                from: profile.cachedModels,
                presetID: profile.presetID,
                filter: profile.modelFilter,
                format: profile.format
            )
        }
        let query = modelSearch.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return base }
        return base.filter { ($0.id + " " + $0.displayName).lowercased().contains(query) }
    }
}
