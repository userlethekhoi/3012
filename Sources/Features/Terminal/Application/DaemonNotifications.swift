import UIKit
import UserNotifications
import SwiftUI

@MainActor
enum DaemonNotifications {
    static let key = "3012.daemonAlerts"
    static let category = "3012.daemon"
    static let open = Notification.Name("3012.openDaemon")
    static var pending = false
    static let stop = "3012.daemon.stop"
    static let manage = "3012.daemon.manage"
    static let center = UNUserNotificationCenter.current()
    static var enabled: Bool { UserDefaults.standard.bool(forKey: key) }
    private static var services = [UUID: WeakService]()
    private final class WeakService {
        weak var value: LocalDaemonService?
        init(_ value: LocalDaemonService) { self.value = value }
    }

    static func configure() async {
        let actions = [
            UNNotificationAction(identifier: manage, title: L10n.tr("Quản lý", "Manage", zh:"管理", ja:"管理", ko:"관리", ru:"Управление", es:"Gestionar"), options: [.foreground]),
            UNNotificationAction(identifier: stop, title: L10n.tr("Dừng", "Stop"), options: [.destructive,.authenticationRequired])
        ]
        var all = await center.notificationCategories()
        all = all.filter { $0.identifier != category }
        all.insert(UNNotificationCategory(identifier: category, actions: actions, intentIdentifiers: [], options: []))
        center.setNotificationCategories(all)
    }

    static func respond(action: String, id: UUID) {
        if action == stop {
            if let service = services[id]?.value, let job = service.jobs.first(where: { $0.id == id && $0.isRunning }) {
                service.stopJob(pid: job.pid)
            }
            clear(id)
        } else if action == manage || action == UNNotificationDefaultActionIdentifier {
            pending = true
            NotificationCenter.default.post(name: open, object: nil)
        }
    }

    static func clear(_ id: UUID) {
        services[id] = nil
        let ids = [category + id.uuidString]
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    static func update(_ service: LocalDaemonService, expiring: Bool = false) {
        for job in service.jobs {
            let id = job.id
            let existing = services[id] != nil
            guard enabled, UIApplication.shared.applicationState == .background else {
                if existing { clear(id) }
                continue
            }
            guard !existing || expiring || !job.isRunning else { continue }
            if !job.isRunning && !existing { continue }
            if job.isRunning { services[id] = WeakService(service) }
            else { clear(id) }
            let content = UNMutableNotificationContent()
            content.title = "3012 · PID \(job.pid)"
            if job.isRunning {
                content.body = expiring || !service.keepTerminalAliveInBackground
                    ? L10n.tr("iOS có thể tạm dừng tác vụ. Mở 3012 để kiểm tra.", "iOS may suspend this job. Open 3012 to check.", zh:"iOS 可能暂停此任务。打开 3012 查看。", ja:"iOS がタスクを一時停止する可能性があります。3012 で確認してください。", ko:"iOS가 작업을 일시 중지할 수 있습니다. 3012에서 확인하세요.", ru:"iOS может приостановить задачу. Проверьте в 3012.", es:"iOS puede suspender la tarea. Abre 3012 para comprobarlo.")
                    : L10n.tr("Tác vụ đã chuyển sang chạy nền. Nhấn giữ để điều khiển.", "Job moved to the background. Hold for controls.", zh:"任务已转入后台。长按以控制。", ja:"バックグラウンドに移動しました。長押しで操作。", ko:"백그라운드로 전환했습니다. 길게 눌러 제어하세요.", ru:"Задача перешла в фон. Удерживайте для управления.", es:"Tarea en segundo plano. Mantén pulsado para gestionarla.")
                content.categoryIdentifier = category
            } else {
                content.body = L10n.tr("Tiến trình đã dừng.", "Process stopped.", zh:"进程已停止。", ja:"プロセスが停止しました。", ko:"프로세스가 중지되었습니다.", ru:"Процесс остановлен.", es:"Proceso detenido.")
            }
            content.threadIdentifier = category
            content.userInfo = ["daemon":id.uuidString]
            center.add(UNNotificationRequest(identifier: category + id.uuidString, content: content, trigger:nil), withCompletionHandler: nil)
        }
    }
}

struct DaemonAlertSwitch: View {
    @AppStorage("3012.daemonAlerts") var enabled = false
    @State private var denied = false
    var body: some View {
        Toggle(L10n.tr("Thông báo tác vụ nền", "Background job alerts", zh:"后台任务通知", ja:"バックグラウンド通知", ko:"백그라운드 알림", ru:"Фоновые уведомления", es:"Avisos de tareas en segundo plano"), isOn: Binding(get:{enabled},set:{ value in
            if !value { enabled = false; return }
            Task { @MainActor in
                await DaemonNotifications.configure()
                enabled = (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])) == true
                denied = !enabled
            }
        }))
        if denied, let url = URL(string: UIApplication.openSettingsURLString) {
            Link(L10n.tr("Cài đặt", "Settings"), destination: url)
        }
        Text(L10n.tr("iOS có thể tạm dừng bot khi khóa máy. Để chạy liên tục, hãy dùng VPS.", "iOS may pause bots while locked. Use a VPS for continuous operation.", zh:"锁屏时 iOS 可能暂停机器人。持续运行请使用 VPS。", ja:"ロック時は停止する場合があります。常時稼働には VPS を使用してください。", ko:"화면 잠금 시 봇이 중지될 수 있습니다. 계속 실행하려면 VPS를 사용하세요.", ru:"iOS может приостановить бота при блокировке. Для постоянной работы используйте VPS.", es:"iOS puede pausar los bots al bloquear. Usa un VPS para ejecutarlos continuamente."))
            .font(.footnote).foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
    }
}
