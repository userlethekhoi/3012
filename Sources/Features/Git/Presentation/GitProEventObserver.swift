import Darwin
import Foundation
import SwiftUI
import UIKit

struct GitProCacheObserverModifier: ViewModifier {
    let activeTabContent: String
    let oldVersionID: String
    let newVersionID: String
    let snapshotCount: Int
    let selectedIgnorePresetIDs: Set<String>
    let existingGitIgnoreContent: String
    let shareablePairURL: String
    let onActiveContentChanged: () -> Void
    let onVersionSelectionChanged: () -> Void
    let onSnapshotCountChanged: () -> Void
    let onIgnoreInputChanged: () -> Void
    let onPairURLChanged: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: activeTabContent) { _ in
                onActiveContentChanged()
            }
            .onChange(of: oldVersionID) { _ in
                onVersionSelectionChanged()
            }
            .onChange(of: newVersionID) { _ in
                onVersionSelectionChanged()
            }
            .onChange(of: snapshotCount) { _ in
                onSnapshotCountChanged()
            }
            .onChange(of: selectedIgnorePresetIDs) { _ in
                onIgnoreInputChanged()
            }
            .onChange(of: existingGitIgnoreContent) { _ in
                onIgnoreInputChanged()
            }
            .onChange(of: shareablePairURL) { _ in
                onPairURLChanged()
            }
    }
}
