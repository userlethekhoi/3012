import SwiftUI

/// Bundled vector assets: no logo network requests, API keys or extra chat latency.
struct AIProviderLogo: View {
    let brand: AIProviderBrand?
    var size: CGFloat = 18
    var fallback: String = "cube"
    var tint: Color? = nil

    private var resolvedTint: Color {
        tint ?? .primary
    }

    private func isTemplateBrand(_ brand: AIProviderBrand) -> Bool {
        switch brand {
        case .openai, .apple, .groq, .kimi, .lmstudio, .ollama, .xai, .zai:
            return true
        default:
            return false
        }
    }

    var body: some View {
        Group {
            if let brand {
                if let symbol = brand.sfSymbolName {
                    Image(systemName: symbol)
                        .resizable()
                        .scaledToFit()
                        .foregroundColor(resolvedTint)
                        .accessibilityLabel(Text(brand.displayName))
                } else if isTemplateBrand(brand) {
                    Image(brand.assetName)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .foregroundColor(resolvedTint)
                        .accessibilityLabel(Text(brand.displayName))
                } else {
                    Image(brand.assetName)
                        .renderingMode(.original)
                        .resizable()
                        .scaledToFit()
                        .accessibilityLabel(Text(brand.displayName))
                }
            } else {
                Image(systemName: fallback)
                    .resizable()
                    .scaledToFit()
                    .foregroundColor(resolvedTint)
                    .accessibilityLabel(Text("AI"))
            }
        }
        .frame(width: size, height: size)
    }
}
