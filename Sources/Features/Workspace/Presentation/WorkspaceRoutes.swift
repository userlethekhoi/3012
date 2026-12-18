import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

public enum MarkdownDisplayMode: String, CaseIterable, Identifiable {
    case editor = "Code"
    case split = "Split"
    case preview = "Preview"

    public var id: String { rawValue }
}

enum V7StudioSheetRoute: Identifiable, Equatable {
    case aiProIntelligence
    case editorProTools(initialTab: Int)
    case dualSplitEditor
    case jupyterNotebook
    case hexAssetStudio
    case gitProStudio(initialTab: Int)
    case debugTestOps(initialTab: Int)
    case devOpsCloudStudio(initialTab: Int)
    case securityVaultSync(initialTab: Int)
    case productivityTour(initialTab: Int)
    case ecosystemMarketplace(initialTab: Int)

    var id: String {
        switch self {
        case .aiProIntelligence:
            return "aiProIntelligence"
        case .editorProTools(let tab):
            return "editorProTools:\(tab)"
        case .dualSplitEditor:
            return "dualSplitEditor"
        case .jupyterNotebook:
            return "jupyterNotebook"
        case .hexAssetStudio:
            return "hexAssetStudio"
        case .gitProStudio(let tab):
            return "gitProStudio:\(tab)"
        case .debugTestOps(let tab):
            return "debugTestOps:\(tab)"
        case .devOpsCloudStudio(let tab):
            return "devOpsCloudStudio:\(tab)"
        case .securityVaultSync(let tab):
            return "securityVaultSync:\(tab)"
        case .productivityTour(let tab):
            return "productivityTour:\(tab)"
        case .ecosystemMarketplace(let tab):
            return "ecosystemMarketplace:\(tab)"
        }
    }
}

enum ActiveRootSheet: Identifiable, Equatable {
    case syncReview
    case filesSync
    case settings
    case daemonManager
    case themeStudio
    case theosBuilder
    case xtoolBuilder
    case commandPalette
    case symbolOutline
    case languagePicker
    case timeline
    case codeSnap
    case inlineAIEdit
    case mergeConflict
    case serverKiosk
    case aiArena
    case skillHub
    case pcSync
    case cloudHub(CloudHubLink?)
    case liveShare
    case powerTools
    case openFolderHub
    case github(initialTab: Int)
    case sshQuick
    case connectionsHub
    case projectAgentTools
    case aiConfig
    case v7Studio(V7StudioSheetRoute)

    var id: String {
        switch self {
        case .syncReview: return "syncReview"
        case .filesSync: return "filesSync"
        case .settings: return "settings"
        case .daemonManager: return "daemonManager"
        case .themeStudio: return "themeStudio"
        case .theosBuilder: return "theosBuilder"
        case .xtoolBuilder: return "xtoolBuilder"
        case .commandPalette: return "commandPalette"
        case .symbolOutline: return "symbolOutline"
        case .languagePicker: return "languagePicker"
        case .timeline: return "timeline"
        case .codeSnap: return "codeSnap"
        case .inlineAIEdit: return "inlineAIEdit"
        case .mergeConflict: return "mergeConflict"
        case .serverKiosk: return "serverKiosk"
        case .aiArena: return "aiArena"
        case .skillHub: return "skillHub"
        case .cloudHub(let link): return "hub-" + (link?.path ?? "browse")
        case .pcSync: return "pcSync"
        case .liveShare: return "liveShare"
        case .powerTools: return "powerTools"
        case .openFolderHub: return "openFolderHub"
        case .github(let initialTab): return "github:\(initialTab)"
        case .sshQuick: return "sshQuick"
        case .connectionsHub: return "connectionsHub"
        case .projectAgentTools: return "projectAgentTools"
        case .aiConfig: return "aiConfig"
        case .v7Studio(let route): return "v7Studio:\(route.id)"
        }
    }
}
