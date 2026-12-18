import Foundation
import Combine
import Network
import Citadel
import NIOCore
import NIO
import NIOSSH
import Crypto

extension SSHWorkspaceService {
    // MARK: - Profile Persistence
    public func saveOrUpdateProfile(_ profile: VPSHostProfile, password: String?) {
        if let password, !password.isEmpty {
            KeychainVault.saveString(password, forKey: profile.keychainPasswordKey)
        }
        if let idx = savedProfiles.firstIndex(where: { $0.id == profile.id }) {
            savedProfiles[idx] = profile
        } else {
            savedProfiles.append(profile)
        }
    }

    public func deleteProfile(_ profile: VPSHostProfile) {
        KeychainVault.delete(forKey: profile.keychainPasswordKey)
        savedProfiles.removeAll { $0.id == profile.id }
    }
}
