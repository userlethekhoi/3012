import Foundation

/// The same commands are exercised against real processes by the runtime tests.
enum RemoteRunProtocol {
    static func launch(_ directory: String) -> String {
        let q = AgentTestScript.quote(directory)
        return "touch \(q)/lease && nohup python3 \(q)/supervisor.py run \(q) </dev/null >/dev/null 2>&1 &"
    }

    static func poll(_ directory: String, cancel: Bool = false) -> String {
        let q = AgentTestScript.quote(directory)
        return "python3 \(q)/supervisor.py \(cancel ? "cancel" : "poll") \(q)"
    }

    static func request(command: String, timeout: Double = 120, lease: Double = 20) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["command": command, "timeout": timeout, "lease": lease])
    }

    struct Status: Decodable {
        let state: String
        let reason: String?
        let exitCode: Int?
        let output: String?
    }

    static func status(_ output: String) throws -> Status {
        let value = try JSONDecoder().decode(Status.self, from: Data(output.utf8))
        guard value.state == "running" || (value.state == "finished" && value.exitCode != nil && value.output != nil) else {
            throw ProjectAgentFailure.recovery("Runner did not acknowledge process cleanup")
        }
        return value
    }
}
