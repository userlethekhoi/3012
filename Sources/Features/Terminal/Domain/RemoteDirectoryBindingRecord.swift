import Foundation

struct RemoteDirectoryBindingRecord: Codable {
    let localCanonicalPath: String
    let remotePath: String
    let profileID: UUID
}
