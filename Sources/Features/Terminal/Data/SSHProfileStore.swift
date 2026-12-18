import Foundation

/// Metadata only. Credentials stay in the Keychain under the existing profile UUID.
struct SSHProfileStore {
    let defaults: UserDefaults
    private let profilesKey = "3012.vpsProfiles"
    private let bindingsKey = "3012.vpsDirectoryBindings"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func profiles() -> [VPSHostProfile]? {
        read([VPSHostProfile].self, key: profilesKey)
    }

    func bindings() -> [RemoteDirectoryBindingRecord]? {
        read([RemoteDirectoryBindingRecord].self, key: bindingsKey)
    }

    func saveProfiles(_ profiles: [VPSHostProfile]) {
        save(profiles, key: profilesKey)
    }

    func saveBindings(_ bindings: [RemoteDirectoryBindingRecord]) {
        save(bindings, key: bindingsKey)
    }

    private func read<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func save<T: Encodable>(_ value: T, key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }
}
