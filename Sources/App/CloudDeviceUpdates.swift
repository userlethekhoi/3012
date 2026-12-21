import Foundation
import MetricKit
import SwiftUI
import UIKit
import UserNotifications

final class AppPushDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        CloudDeviceUpdates.shared.register(token)
    }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        CloudDeviceUpdates.shared.registrationFailed()
    }
}

@MainActor
final class CloudDeviceUpdates: NSObject, ObservableObject, MXMetricManagerSubscriber {
    static let shared = CloudDeviceUpdates()
    static let check = Notification.Name("3012.check.release")
    private let defaults = UserDefaults.standard
    @Published var unavailable = false
    @Published var failed = false
    @Published var pushReady = UserDefaults.standard.string(forKey: "3012.pushBundle") == Bundle.main.bundleIdentifier && Bundle.main.bundleIdentifier != nil {
        didSet { defaults.set(pushReady ? Bundle.main.bundleIdentifier : nil, forKey: "3012.pushBundle") }
    }
    private var registered = false
    private var token: String?
    private var syncing = false
    private var retry = false
    private var analytics: Bool { defaults.bool(forKey: "3012.reportHealth") }
    private var push: Bool { defaults.bool(forKey: "3012.releasePush") }

    // Only a two-digit cohort goes to bootstrap. No device identifier is needed for rollout.
    static var cohort: Int {
        let d = UserDefaults.standard
        if let n = d.object(forKey: "3012.cohort") as? Int, (0..<100).contains(n) { return n }
        let n = Int.random(in: 0..<100)
        d.set(n, forKey: "3012.cohort")
        return n
    }

    func activate() {
        if analytics != registered {
            if analytics { MXMetricManager.shared.add(self) }
            else { MXMetricManager.shared.remove(self) }
            registered = analytics
        }
        if !analytics {
            defaults.removeObject(forKey: "3012.diagnostics")
            defaults.removeObject(forKey: "3012.lastDiagnostic")
        }
        if push && pushReady {
            UIApplication.shared.registerForRemoteNotifications()
        } else {
            token = nil
        }
        sync()
    }

    func requestPush() async {
        guard pushReady, (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true else {
            registrationFailed()
            return
        }
        unavailable = false
        defaults.set(true, forKey: "3012.releasePush")
        activate()
    }

    func registrationFailed() {
        unavailable = true
        defaults.set(false, forKey: "3012.releasePush")
        token = nil
        sync()
    }

    func register(_ data: Data) {
        guard push, pushReady else { return }
        token = data.map { String(format: "%02x", $0) }.joined()
        sync()
    }

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let reports = payloads.map { ($0.timeStampEnd.timeIntervalSince1970, $0.crashDiagnostics?.count ?? 0) }
        Task { @MainActor in
            guard analytics else { return }
            for (end, count) in reports.sorted(by: { $0.0 < $1.0 }) where end > defaults.double(forKey: "3012.lastDiagnostic") {
                defaults.set(end, forKey: "3012.lastDiagnostic")
                defaults.set(defaults.integer(forKey: "3012.diagnostics") + count, forKey: "3012.diagnostics")
            }
            sync()
        }
    }

    func sync() {
        if push && pushReady && token == nil { return }
        if syncing { retry = true; return }
        let account = CloudAccountService.shared
        let origin = CloudBootstrapCore.defaultBaseURL
        guard CloudAccountCore.isSameCloudOrigin(account.currentBaseURL, origin),
              !account.sessionToken.isEmpty,
              let url = URL(string: origin + "/v1/app/device") else { return }
        let key = "3012.healthID"
        let existing = defaults.string(forKey: key)
        guard analytics || token != nil || existing != nil else { return }
        let id = existing ?? UUID().uuidString
        defaults.set(id, forKey: key)
        var body: [String: Any] = ["id": id, "analytics": analytics,
            "channel": defaults.bool(forKey: "3012.beta") ? "beta" : "stable", "cohort": Self.cohort,
            "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0",
            "build": Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0]
        if analytics {
            body["device"] = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
            body["os"] = UIDevice.current.systemVersion
            body["crashes"] = defaults.integer(forKey: "3012.diagnostics")
        }
        if let token, push {
            body["token"] = token
            body["bundle"] = Bundle.main.bundleIdentifier
        }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("Bearer " + account.sessionToken, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        syncing = true
        Task {
            defer {
                syncing = false
                if retry { retry = false; sync() }
            }
            let session = URLSession(configuration: .ephemeral, delegate: FreeLLMDirectoryRedirectBlocker(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let result = try? await session.data(for: request)
            failed = (result?.1 as? HTTPURLResponse)?.statusCode != 200
            if !failed && !analytics && !push && !retry { defaults.removeObject(forKey: key) }
        }
    }
}

struct ReleasePreferences: View {
    @ObservedObject var service: AIAgentService
    @ObservedObject private var device = CloudDeviceUpdates.shared
    @AppStorage("3012.beta") private var beta = false
    @AppStorage("3012.reportHealth") private var metrics = false
    @AppStorage("3012.releaseBanner") private var releaseBanner = true
    @AppStorage("3012.releasePush") private var push = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(L10n.tr("Nhận bản Beta", "Include beta releases"), isOn: $beta)
                .frame(minHeight: 44)
                .disabled(service.isCheckingCloudBootstrap)
                .onChange(of: beta) { selected in
                    guard UserDefaults.standard.bool(forKey: "3012.cachedBeta") != selected else { return }
                    Task {
                        _ = await service.refreshCloudBootstrap(force: true)
                        if UserDefaults.standard.bool(forKey: "3012.cachedBeta") != beta {
                            beta.toggle()
                        } else {
                            device.sync()
                        }
                    }
                }
            Divider()
            Toggle(L10n.tr("Thông báo bản mới trong app", "In-app release alerts"), isOn: $releaseBanner)
                .frame(minHeight: 44)
            Text(L10n.tr("Tắt để ẩn lời nhắc trong trình soạn thảo. Cập nhật bắt buộc vẫn hiển thị.", "Turn off to hide editor reminders. Required updates still appear."))
                .font(.caption).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            Toggle(L10n.tr("Thông báo đẩy qua iOS", "iOS push notifications"), isOn: Binding(get: { push }, set: { enabled in
                if enabled { Task { await device.requestPush() } }
                else { push = false; device.activate() }
            }))
                .frame(minHeight: 44)
                .disabled(!device.pushReady && !push)
            if !device.pushReady || device.unavailable {
                Text(!device.pushReady
                     ? L10n.tr("3012 Cloud chưa hỗ trợ thông báo đẩy cho bản cài này.", "3012 Cloud push is unavailable for this installation.")
                     : L10n.tr("Đăng ký thất bại. Kiểm tra quyền thông báo iOS và chữ ký ứng dụng.", "Registration failed. Check iOS notification permissions and app signing."))
                    .font(.caption).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Toggle(L10n.tr("Chia sẻ thống kê ổn định", "Share stability statistics"), isOn: $metrics)
                .frame(minHeight: 44)
                .onChange(of: metrics) { _ in Task { device.activate() } }
            Text(L10n.tr("Gửi mã cài đặt ngẫu nhiên, loại máy, phiên bản iOS, bản app và số lần gặp sự cố. Không gửi mã nguồn.", "Shares a random installation ID, device family, iOS, app version and crash counts. No source code."))
                .font(.caption).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if device.failed {
                Button(L10n.tr("Thử đồng bộ lại", "Retry device sync")) { device.sync() }
            }
        }.font(.subheadline)
            .toggleStyle(.switch)
            .fixedSize(horizontal: false, vertical: true)
    }
}
