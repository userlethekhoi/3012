import Foundation
#if canImport(CoreFoundation)
import CoreFoundation
#endif
#if canImport(Darwin)
import Darwin
#endif
#if canImport(FoundationModels)
import FoundationModels
#endif

extension AIProviderClient {
    // MARK: Apple On-Device (Foundation Models, fully offline)

    public static func appleOnDeviceStatus() -> (available: Bool, detail: String) {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return (true, "Sẵn sàng — chạy hoàn toàn offline trên thiết bị, không gửi dữ liệu ra ngoài.")
            case .unavailable(let reason):
                return (false, "Chưa khả dụng trên máy này (\(String(describing: reason))). Hãy bật Apple Intelligence trong Cài đặt.")
            @unknown default:
                return (false, "Apple Intelligence chưa khả dụng trên máy này.")
            }
        }
        #endif
        return (false, "Cần iOS 26 trở lên và thiết bị hỗ trợ Apple Intelligence (iPhone 15 Pro trở lên, iPad M1 trở lên).")
    }

    static func runAppleOnDevice(system: String, history: [AIChatTurn], emit: (String) -> Void) async throws {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let status = appleOnDeviceStatus()
            guard status.available else { throw AIProviderError.unavailable(status.detail) }
            var transcript = ""
            for turn in history.suffix(6) {
                let raw = turn.attachments.isEmpty ? turn.text : "\(turn.text)\n[Attached \(turn.attachments.count) image(s)]"
                let clipped = raw.count > 1800 ? String(raw.suffix(1800)) : raw
                transcript += (turn.role == .user ? "User: " : "Assistant: ") + clipped + "\n\n"
            }
            let sysPrefix = system.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? ""
                : String(system.prefix(3500)) + "\n\n"
            let remainingBudget = max(1000, 11_000 - sysPrefix.count)
            let tail = transcript + "Assistant:"
            let boundedTail = tail.count > remainingBudget ? String(tail.suffix(remainingBudget)) : tail
            let prompt = sysPrefix + boundedTail
            let session = LanguageModelSession()
            let response = try await session.respond(to: prompt)
            emit(response.content)
            return
        }
        #endif
        throw AIProviderError.unavailable(appleOnDeviceStatus().detail)
    }
}
