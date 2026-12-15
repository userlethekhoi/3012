import Foundation

public struct GitHubPullRequestItem: Identifiable, Equatable, Sendable {
    public let id: Int
    public let number: Int
    public let title: String
    public let body: String
    public let state: String
    public let isDraft: Bool
    public let authorLogin: String
    public let headRef: String
    public let baseRef: String
    public let htmlURL: String
    public let updatedAt: Date
    public let additions: Int
    public let deletions: Int
    public let changedFilesCount: Int

    public init(
        id: Int,
        number: Int,
        title: String,
        body: String,
        state: String,
        isDraft: Bool,
        authorLogin: String,
        headRef: String,
        baseRef: String,
        htmlURL: String,
        updatedAt: Date,
        additions: Int = 0,
        deletions: Int = 0,
        changedFilesCount: Int = 0
    ) {
        self.id = id
        self.number = number
        self.title = title
        self.body = body
        self.state = state
        self.isDraft = isDraft
        self.authorLogin = authorLogin
        self.headRef = headRef
        self.baseRef = baseRef
        self.htmlURL = htmlURL
        self.updatedAt = updatedAt
        self.additions = additions
        self.deletions = deletions
        self.changedFilesCount = changedFilesCount
    }
}

public struct GitHubPRFileChange: Identifiable, Equatable, Sendable {
    public var id: String { filename }
    public let filename: String
    public let status: String // "added", "modified", "removed", "renamed"
    public let additions: Int
    public let deletions: Int
    public let patch: String

    public init(filename: String, status: String, additions: Int, deletions: Int, patch: String) {
        self.filename = filename
        self.status = status
        self.additions = additions
        self.deletions = deletions
        self.patch = patch
    }
}

public struct GitHubIssueItem: Identifiable, Equatable, Sendable {
    public let id: Int
    public let number: Int
    public let title: String
    public let body: String
    public let state: String
    public let authorLogin: String
    public let labels: [String]
    public let commentsCount: Int
    public let htmlURL: String
    public let updatedAt: Date

    public init(
        id: Int,
        number: Int,
        title: String,
        body: String,
        state: String,
        authorLogin: String,
        labels: [String],
        commentsCount: Int,
        htmlURL: String,
        updatedAt: Date
    ) {
        self.id = id
        self.number = number
        self.title = title
        self.body = body
        self.state = state
        self.authorLogin = authorLogin
        self.labels = labels
        self.commentsCount = commentsCount
        self.htmlURL = htmlURL
        self.updatedAt = updatedAt
    }
}

public enum GitHubMergeMethod: String, CaseIterable, Identifiable, Sendable {
    case merge = "merge"
    case squash = "squash"
    case rebase = "rebase"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .merge: return "Merge Commit"
        case .squash: return "Squash & Merge"
        case .rebase: return "Rebase & Merge"
        }
    }
}

public enum GitHubReviewEvent: String, CaseIterable, Identifiable, Sendable {
    case approve = "APPROVE"
    case comment = "COMMENT"
    case requestChanges = "REQUEST_CHANGES"

    public var id: String { rawValue }
}

/// Pure-Swift JSON parsers for GitHub Pull Requests, PR Diff Files, and Issues.
public enum GitHubPRCore {
    public static func parsePullRequests(from data: Data, owner: String, repo: String) -> [GitHubPullRequestItem] {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        return arr.compactMap { item in
            guard let id = strictJSONInt(item["id"]),
                  let number = strictJSONInt(item["number"]),
                  let title = item["title"] as? String else { return nil }
            let body = (item["body"] as? String) ?? ""
            let state = (item["state"] as? String) ?? "open"
            let isDraft = strictJSONBool(item["draft"]) ?? false
            let user = item["user"] as? [String: Any]
            let author = (user?["login"] as? String) ?? "unknown"
            let head = (item["head"] as? [String: Any])?["ref"] as? String ?? ""
            let base = (item["base"] as? [String: Any])?["ref"] as? String ?? "main"
            let htmlURL = (item["html_url"] as? String) ?? "https://github.com/\(owner)/\(repo)/pull/\(number)"
            let updatedStr = (item["updated_at"] as? String) ?? (item["created_at"] as? String)
            let updatedAt = updatedStr.flatMap { iso.date(from: $0) } ?? Date()
            return GitHubPullRequestItem(
                id: id,
                number: number,
                title: title,
                body: body,
                state: state,
                isDraft: isDraft,
                authorLogin: author,
                headRef: head,
                baseRef: base,
                htmlURL: htmlURL,
                updatedAt: updatedAt,
                additions: strictJSONInt(item["additions"]) ?? 0,
                deletions: strictJSONInt(item["deletions"]) ?? 0,
                changedFilesCount: strictJSONInt(item["changed_files"]) ?? 0
            )
        }
    }

    public static func parsePRFiles(from data: Data) -> [GitHubPRFileChange] {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return arr.compactMap { item in
            guard let filename = item["filename"] as? String else { return nil }
            return GitHubPRFileChange(
                filename: filename,
                status: (item["status"] as? String) ?? "modified",
                additions: strictJSONInt(item["additions"]) ?? 0,
                deletions: strictJSONInt(item["deletions"]) ?? 0,
                patch: (item["patch"] as? String) ?? ""
            )
        }
    }

    public static func parseIssues(from data: Data, owner: String, repo: String) -> [GitHubIssueItem] {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        return arr.compactMap { item in
            // GitHub's /issues endpoint includes PRs with a "pull_request" key — exclude them cleanly.
            if item["pull_request"] != nil { return nil }
            guard let id = strictJSONInt(item["id"]),
                  let number = strictJSONInt(item["number"]),
                  let title = item["title"] as? String else { return nil }
            let body = (item["body"] as? String) ?? ""
            let state = (item["state"] as? String) ?? "open"
            let author = ((item["user"] as? [String: Any])?["login"] as? String) ?? "unknown"
            let rawLabels = (item["labels"] as? [[String: Any]]) ?? []
            let labels = rawLabels.compactMap { $0["name"] as? String }
            let comments = strictJSONInt(item["comments"]) ?? 0
            let htmlURL = (item["html_url"] as? String) ?? "https://github.com/\(owner)/\(repo)/issues/\(number)"
            let updatedStr = (item["updated_at"] as? String) ?? (item["created_at"] as? String)
            let updatedAt = updatedStr.flatMap { iso.date(from: $0) } ?? Date()
            return GitHubIssueItem(
                id: id,
                number: number,
                title: title,
                body: body,
                state: state,
                authorLogin: author,
                labels: labels,
                commentsCount: comments,
                htmlURL: htmlURL,
                updatedAt: updatedAt
            )
        }
    }

    public static func parseOwnerAndRepo(from raw: String) -> (owner: String, repo: String)? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("https://github.com/") {
            cleaned = String(cleaned.dropFirst("https://github.com/".count))
        } else if cleaned.hasPrefix("http://github.com/") {
            cleaned = String(cleaned.dropFirst("http://github.com/".count))
        }
        if cleaned.hasSuffix(".git") {
            cleaned = String(cleaned.dropLast(4))
        }
        let parts = cleaned.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 2 else { return nil }
        return (parts[0], parts[1])
    }

    private static func isJSONBool(_ value: Any) -> Bool {
        #if os(Linux)
        return value is Bool
        #else
        if let num = value as? NSNumber, type(of: num) == type(of: NSNumber(value: true)) {
            return true
        }
        return false
        #endif
    }

    private static func strictJSONBool(_ value: Any?) -> Bool? {
        guard let value, !(value is NSNull), isJSONBool(value) else { return nil }
        return value as? Bool
    }

    private static func strictJSONInt(_ value: Any?) -> Int? {
        guard let value, !(value is NSNull), !isJSONBool(value) else { return nil }
        if let i = value as? Int { return i }
        if let i64 = value as? Int64 { return Int(exactly: i64) }
        if let u64 = value as? UInt64 { return Int(exactly: u64) }
        return nil
    }
}
