import Foundation
#if canImport(CoreFoundation) && (os(macOS) || os(iOS) || os(tvOS) || os(watchOS))
import CoreFoundation
#endif

public enum SmartModelRouter {
    public enum RouteIntent: String, Codable, Equatable, Sendable {
        case fastLookupOrCompact
        case deepCoding
        case crossModelReview
    }

    public struct ProfileCandidate: Equatable, Sendable {
        public let id: UUID
        public let presetID: String
        public let modelID: String
        public let isBusinessIsolated: Bool
        public let isReady: Bool
        public let isFast: Bool

        public init(
            id: UUID,
            presetID: String,
            modelID: String,
            isBusinessIsolated: Bool,
            isReady: Bool,
            isFast: Bool
        ) {
            self.id = id
            self.presetID = presetID
            self.modelID = modelID
            self.isBusinessIsolated = isBusinessIsolated
            self.isReady = isReady
            self.isFast = isFast
        }
    }

    public static func selectProfile(
        intent: RouteIntent,
        active: ProfileCandidate,
        all: [ProfileCandidate],
        preferredFastID: UUID? = nil,
        preferredStrongID: UUID? = nil
    ) -> UUID {
        // Hard privacy invariant: NEVER route data away from a Business-isolated workspace!
        if active.isBusinessIsolated {
            return active.id
        }

        let eligible = all.filter { $0.isReady && !$0.isBusinessIsolated }

        switch intent {
        case .fastLookupOrCompact:
            if let preferredFastID, eligible.contains(where: { $0.id == preferredFastID }) {
                return preferredFastID
            }
            if active.isFast && active.isReady {
                return active.id
            }
            if let fast = eligible.first(where: { $0.isFast }) {
                return fast.id
            }
            return active.id

        case .deepCoding:
            if let preferredStrongID, eligible.contains(where: { $0.id == preferredStrongID }) {
                return preferredStrongID
            }
            if !active.isFast && active.isReady {
                return active.id
            }
            if let strong = eligible.first(where: { !$0.isFast }) {
                return strong.id
            }
            return active.id

        case .crossModelReview:
            let others = eligible.filter { $0.id != active.id }
            // Prefer strong model from a different provider/preset first
            if let diffProviderStrong = others.first(where: { $0.presetID != active.presetID && !$0.isFast }) {
                return diffProviderStrong.id
            }
            if let diffProviderAny = others.first(where: { $0.presetID != active.presetID }) {
                return diffProviderAny.id
            }
            if let diffModelStrong = others.first(where: { $0.modelID.lowercased() != active.modelID.lowercased() && !$0.isFast }) {
                return diffModelStrong.id
            }
            if let diffModelAny = others.first(where: { $0.modelID.lowercased() != active.modelID.lowercased() }) {
                return diffModelAny.id
            }
            return active.id
        }
    }
}

// MARK: - 10. Queued Prompt Model
