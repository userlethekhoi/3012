import SwiftUI

/// Bundled vector assets: no logo network requests, API keys or extra chat latency.
struct AIProviderLogo: View {
    let brand: AIProviderBrand?
    var size: CGFloat = 18
    var fallback = "cube"
    var body: some View {
        Group {
            if let brand {
                if let symbol = brand.sfSymbolName {
                    Image(systemName: symbol).resizable().scaledToFit()
                        .foregroundColor(.primary)
                        .accessibilityLabel(Text(brand.displayName))
                } else {
                    Image(brand.assetName).resizable().scaledToFit()
                        .foregroundColor(.primary)
                        .accessibilityLabel(Text(brand.displayName))
                }
            } else {
                Image(systemName: fallback).resizable().scaledToFit()
                    .accessibilityLabel(Text("AI"))
            }
        }
        .frame(width: size, height: size)
    }
}
