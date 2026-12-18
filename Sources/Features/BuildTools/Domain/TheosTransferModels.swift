import Combine
import Darwin
import Foundation
import CryptoKit
import ZIPFoundation

struct TheosBuildJobResponse: Decodable {
    struct FileEntry: Decodable {
        let name: String
        let size: Int64
    }

    let id: String
    let state: String
    let position: Int?
    let priorityBuild: Bool?
    let log: String?
    let logOffset: Int?
    let logTruncated: Bool?
    let exitCode: Int?
    let error: String?
    let files: [FileEntry]?
    let elapsed: Double?
}

struct TheosServerErrorResponse: Decodable {
    let error: String?
    let message: String?
}

struct TheosHealthResponse: Decodable {
    struct Limits: Decodable {
        let maxUploadMB: Int?
        let maxProjectMB: Int?
        let casBatchMB: Int?
        let timeoutSec: Int?
        let perDeviceHour: Int?
    }

    let ok: Bool
    let version: String?
    let casDelta: Bool?
    let queued: Int?
    let running: Int?
    let capacity: Int?
    let limits: Limits?
}

struct TheosCASCheckResponse: Decodable {
    let ok: Bool?
    let missing: [String]
    let chunkMaxBytes: Int?
    let batchMaxBytes: Int?
    let maxProjectMB: Int?
}

struct TheosMissingBlobsResponse: Decodable {
    let error: String?
    let missing: [String]?
    let message: String?
}

struct CASManifestEntry: Encodable, Sendable {
    let path: String
    let size: Int64
    let chunks: [String]
    let exec: Bool
}

struct CASManifestSubmission: Encodable {
    let projectName: String
    let scheme: String
    let clean: Bool
    let files: [CASManifestEntry]
}

struct CASCachedFileRecord: Codable, Sendable {
    let size: Int64
    let mtimeMs: Int64
    let exec: Bool
    let chunks: [String]
}

struct CASChunkLoc: Sendable {
    let fileURL: URL
    let offset: UInt64
    let length: Int
    let sha256Hex: String
    let sha256Raw: Data
}

struct CASWorkspaceScan: Sendable {
    let projectName: String
    let totalBytes: Int64
    let files: [CASManifestEntry]
    let chunksByHash: [String: CASChunkLoc]
    let orderedUniqueHashes: [String]
    let cacheHits: Int
    let truncatedReason: String?
}
