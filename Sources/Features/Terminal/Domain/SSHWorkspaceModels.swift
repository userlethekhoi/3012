import Foundation

public struct VPSHostProfile: Codable, Identifiable, Equatable, Sendable {
    public enum AuthKind: String, Codable, CaseIterable, Identifiable, Sendable {
        case password = "Password"
        case generatedEd25519 = "SSH Key (Ed25519)"

        public var id: String { rawValue }
    }

    public var id: UUID
    public var label: String
    public var host: String
    public var port: Int
    public var username: String
    public var authKind: AuthKind
    public var initialRemotePath: String

    public init(
        id: UUID = UUID(),
        label: String = "My VPS",
        host: String = "",
        port: Int = 22,
        username: String = "root",
        authKind: AuthKind = .password,
        initialRemotePath: String = "."
    ) {
        self.id = id
        self.label = label
        self.host = host
        self.port = port
        self.username = username
        self.authKind = authKind
        self.initialRemotePath = initialRemotePath
    }

    public var keychainPasswordKey: String {
        "vps.password.\(id.uuidString)"
    }
}

public struct SFTPRemoteItem: Identifiable, Equatable {
    public var id: String { fullPath }
    public let name: String
    public let fullPath: String
    public let isDirectory: Bool
    public let sizeBytes: UInt64
}

public struct ActivePortTunnel: Identifiable, Equatable {
    public let id: UUID = UUID()
    public let localPort: UInt16
    public let remoteHost: String
    public let remotePort: UInt16
}
