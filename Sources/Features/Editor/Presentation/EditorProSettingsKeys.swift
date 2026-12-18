import Darwin
import Foundation
import SwiftUI
import UIKit

// MARK: - Persisted UserDefaults Keys for Editor Pro Toggles (#8, #15)

public enum EditorProSettingsKeys {
    public static let enableStickyScroll = "3012.editor.enableStickyScroll"
    public static let enableVimQuickBar = "3012.editor.enableVimQuickBar"
    public static let enableThreeFingerTabSwipe = "3012.editor.enableThreeFingerTabSwipe"
}
