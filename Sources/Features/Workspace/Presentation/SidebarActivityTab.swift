import SwiftUI
import UIKit

public enum SidebarActivityTab: Int, CaseIterable, Identifiable {
    case explorer = 0
    case search = 1
    case git = 2
    case ssh = 3
    case extensions = 4

    public var id: Int { rawValue }

    public var icon: String {
        switch self {
        case .explorer: return "doc.on.doc"
        case .search: return "magnifyingglass"
        case .git: return "arrow.triangle.branch"
        case .ssh: return "server.rack"
        case .extensions: return "square.grid.2x2"
        }
    }

    public var title: String {
        switch self {
        case .explorer: return L10n.tr("TRÌNH DUYỆT FILE", "EXPLORER", zh: "文件管理器", ja: "エクスプローラー", ko: "탐색기", ru: "ПРОВОДНИК", es: "EXPLORADOR")
        case .search: return L10n.tr("TÌM KIẾM", "SEARCH", zh: "搜索", ja: "検索", ko: "검색", ru: "ПОИСК", es: "BUSCAR")
        case .git: return L10n.tr("QUẢN LÝ NGUỒN (GIT)", "SOURCE CONTROL", zh: "源代码管理", ja: "ソース管理", ko: "소스 제어", ru: "СИСТЕМА ВЕРСИЙ", es: "CONTROL DE CÓDIGO")
        case .ssh: return "REMOTE - SSH & SFTP"
        case .extensions: return "OPEN VSX EXTENSIONS"
        }
    }
}
