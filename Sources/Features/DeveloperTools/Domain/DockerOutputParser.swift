import Foundation

public struct DockerContainerInfo: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let image: String
    public let status: String
    public let state: String
    public let ports: String

    public var isRunning: Bool {
        state.lowercased() == "running"
    }

    public init(
        id: String,
        name: String,
        image: String,
        status: String,
        state: String,
        ports: String
    ) {
        self.id = id
        self.name = name
        self.image = image
        self.status = status
        self.state = state
        self.ports = ports
    }
}

public enum DockerAction: Equatable, Sendable {
    case start
    case stop
    case restart
    case logs(tail: Int)
    case composePs
    case composeUp
    case composeDown
}

public enum DockerOutputParser {
    public static let listContainersCommand: String =
        "docker ps -a --format '{{.ID}}\\t{{.Names}}\\t{{.Image}}\\t{{.Status}}\\t{{.State}}\\t{{.Ports}}'"

    public static func buildListContainersCommand() -> String {
        devOpsWrapWithTimeout(listContainersCommand, seconds: 30)
    }

    public static func isValidContainerIDOrName(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 128 else { return false }
        let scalars = Array(value.unicodeScalars)
        guard let first = scalars.first, devOpsIsASCIIAlphaNum(first.value) else {
            return false
        }
        for scalar in scalars.dropFirst() {
            let v = scalar.value
            if devOpsIsASCIIAlphaNum(v) || v == 95 || v == 46 || v == 45 { // _ . -
                continue
            }
            return false
        }
        return true
    }

    public static func parseContainers(_ output: String) -> [DockerContainerInfo] {
        let cleaned = devOpsStripANSI(output).replacingOccurrences(of: "\r\n", with: "\n")
        let lines = cleaned.components(separatedBy: "\n")
        var result: [DockerContainerInfo] = []
        var seenIDs: Set<String> = []

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("[Process exited")
                || line.hasPrefix("[SSH Error]")
                || line.hasPrefix("Chưa kết nối")
                || line.hasPrefix("Cannot connect")
                || line.hasPrefix("CONTAINER ID") {
                continue
            }
            let parts = rawLine.split(separator: "\t", omittingEmptySubsequences: false).map {
                String($0).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard parts.count >= 5 else { continue }
            let id = parts[0]
            let name = parts[1]
            let image = parts[2]
            let status = parts[3]
            let state = parts[4]
            let ports = parts.count >= 6 ? parts[5...].joined(separator: ", ") : ""
            guard !id.isEmpty, !name.isEmpty, isValidContainerIDOrName(id) else { continue }
            guard seenIDs.insert(id).inserted else { continue }
            result.append(DockerContainerInfo(
                id: id,
                name: name,
                image: image,
                status: status,
                state: state,
                ports: ports
            ))
        }
        return result
    }

    public static func buildContainerActionCommand(action: DockerAction, container: String?) -> String? {
        switch action {
        case .start:
            guard let target = container, isValidContainerIDOrName(target) else { return nil }
            return devOpsWrapWithTimeout("docker start \(devOpsShellSingleQuote(target))", seconds: 30)
        case .stop:
            guard let target = container, isValidContainerIDOrName(target) else { return nil }
            return devOpsWrapWithTimeout("docker stop \(devOpsShellSingleQuote(target))", seconds: 30)
        case .restart:
            guard let target = container, isValidContainerIDOrName(target) else { return nil }
            return devOpsWrapWithTimeout("docker restart \(devOpsShellSingleQuote(target))", seconds: 30)
        case .logs(let tail):
            guard let target = container, isValidContainerIDOrName(target) else { return nil }
            let clampedTail = max(10, min(tail, 500))
            let timed = devOpsWrapWithTimeout(
                "docker logs --tail \(clampedTail) \(devOpsShellSingleQuote(target)) 2>&1",
                seconds: 30
            )
            return "(\(timed)) | tail -c 524288"
        case .composePs:
            return composeCommand("ps")
        case .composeUp:
            return composeCommand("up -d")
        case .composeDown:
            return composeCommand("down")
        }
    }

    private static func composeCommand(_ subcommand: String) -> String {
        let v2 = devOpsWrapWithTimeout("docker compose \(subcommand)", seconds: 30)
        let v1 = devOpsWrapWithTimeout("docker-compose \(subcommand)", seconds: 30)
        return "if docker compose version >/dev/null 2>&1; then \(v2); else \(v1); fi"
    }
}

// MARK: - #26 VPS Ops Dashboard
