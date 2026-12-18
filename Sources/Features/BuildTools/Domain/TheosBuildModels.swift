import Combine
import Darwin
import Foundation
import CryptoKit
import ZIPFoundation

public enum TheosBuildMode: String, CaseIterable, Identifiable, Codable {
    case communityServer = "communityServer"
    case directVPSTerminal = "directVPSTerminal"
    case privateSSHVPS = "privateSSHVPS"
    case offlineExport = "offlineExport"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .communityServer: return L10n.tr("Máy chủ 3012 Nhanh (Không cần VPS • Tới 300MB)", "3012 Fast Build Server (No VPS • Up to 300MB)")
        case .directVPSTerminal: return L10n.tr("Terminal Linux VPS Trực Tiếp (Không Gửi Lại Zip)", "Direct Linux VPS Terminal (Live Make / Zero Zip)")
        case .privateSSHVPS: return L10n.tr("VPS SSH Nền (Đồng Bộ Delta & Kéo .deb)", "Private SSH VPS (Delta Sync & Auto Pull)")
        case .offlineExport: return L10n.tr("Ngoại tuyến (.zip + GitHub Actions)", "Offline Export (.zip + GitHub Actions)")
        }
    }

    public var subtitle: String {
        switch self {
        case .communityServer: return L10n.tr("Đồng bộ delta SHA-256 (chỉ gửi file vừa sửa, giữ cache .theos, build trong vài giây)", "SHA-256 delta sync (uploads changed chunks only, keeps .theos cache for fast builds)")
        case .directVPSTerminal: return L10n.tr("Chạy make trực tiếp trong Terminal SSH VPS; giữ cache .theos hoặc sửa trực tiếp file trên VPS", "Runs make directly in live VPS SSH Terminal; keeps .theos cache or edits remote files live")
        case .privateSSHVPS: return L10n.tr("Chỉ tải file thay đổi qua SSH (SHA-256), giữ cache .theos và tự tải .deb về máy", "Uploads only changed files over SSH, keeps .theos cache and fetches .deb/.dylib")
        case .offlineExport: return L10n.tr("Tạo sẵn GitHub Actions workflow & đóng gói .zip sạch để tự build", "Generates GitHub Actions workflow & clean .zip archive")
        }
    }
}

public enum TheosPackageScheme: String, CaseIterable, Identifiable, Codable {
    case rootless = "rootless"
    case roothide = "roothide"
    case rootful = "rootful"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .rootless: return L10n.tr("Rootless (/var/jb — iOS 15+ Dopamine/Palera1n)", "Rootless (/var/jb — iOS 15+ Dopamine/Palera1n)")
        case .roothide: return L10n.tr("RootHide (Ẩn Jailbreak)", "RootHide (Hide Jailbreak)")
        case .rootful: return L10n.tr("Rootful (iOS 14 trở xuống)", "Rootful (Legacy iOS 14 & below)")
        }
    }
}

public enum TheosTemplateKind: String, CaseIterable, Identifiable {
    case standardTweak = "standardTweak"
    case modMenuDylib = "modMenuDylib"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .standardTweak: return L10n.tr("Logos Tweak (.x -> .deb / .dylib)", "Logos Tweak (.x -> .deb / .dylib)")
        case .modMenuDylib: return L10n.tr("Floating Mod Menu HUD (.xm + Objective-C++ UI -> .dylib / .deb)", "Floating Mod Menu HUD (.xm + Objective-C++ UI -> .dylib / .deb)")
        }
    }

    public var summary: String {
        switch self {
        case .standardTweak:
            return L10n.tr(
                "Makefile + Tweak.x + control + plist chuẩn Theos. Phù hợp tweak hệ thống hoặc app.",
                "Standard Theos Makefile + Tweak.x + control + plist. Ideal for system or app tweaks."
            )
        case .modMenuDylib:
            return L10n.tr(
                "Kèm cửa sổ HUD nổi kéo thả được (MenuOverlayView.h/.mm) với công tắc lưu trạng thái.",
                "Includes draggable floating HUD window (MenuOverlayView.h/.mm) with persistent toggles."
            )
        }
    }
}

public struct TheosArtifactItem: Identifiable, Equatable {
    public let id: String
    public let name: String
    public let size: Int64
    public let localURL: URL

    public init(name: String, size: Int64, localURL: URL) {
        self.id = localURL.path
        self.name = name
        self.size = size
        self.localURL = localURL
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}
