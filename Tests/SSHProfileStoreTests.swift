import Foundation

@main
enum SSHProfileStoreTests {
    static func main() throws {
        let suite = "SSHProfileStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SSHProfileStore(defaults: defaults)
        let id = UUID()
        let profile = """
        [{"id":"\(id)","label":"Máy mẫu","host":"example.invalid","port":2222,
          "username":"test","authKind":"Password","initialRemotePath":"/project"}]
        """
        let binding = """
        [{"localCanonicalPath":"/tmp/demo","remotePath":"/project","profileID":"\(id)"}]
        """
        defaults.set(Data(profile.utf8), forKey: "3012.vpsProfiles")
        defaults.set(Data(binding.utf8), forKey: "3012.vpsDirectoryBindings")
        let profiles = store.profiles()!
        let bindings = store.bindings()!
        precondition(profiles.first?.keychainPasswordKey == "vps.password.\(id)")
        precondition(bindings.first?.profileID == id && profiles.first?.port == 2222)
        store.saveProfiles(profiles)
        store.saveBindings(bindings)
        let reopened = SSHProfileStore(defaults: defaults)
        precondition(reopened.profiles() == profiles)
        precondition(reopened.bindings()?.first?.remotePath == "/project")
        let old = try JSONSerialization.jsonObject(with: Data(profile.utf8)) as! NSArray
        let saved = try JSONSerialization.jsonObject(with: defaults.data(forKey: "3012.vpsProfiles")!) as! NSArray
        precondition(saved == old)
        let corrupt = Data("invalid".utf8)
        defaults.set(corrupt, forKey: "3012.vpsProfiles")
        precondition(reopened.profiles() == nil)
        precondition(defaults.data(forKey: "3012.vpsProfiles") == corrupt)
    }
}
