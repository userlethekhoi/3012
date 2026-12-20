import SwiftUI

struct CloudAccountRow: View {
    @ObservedObject private var account = CloudAccountService.shared
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 8) {
                Image(systemName: account.accountOffline ? "icloud.slash" : "person.crop.circle").font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.user?.username ?? "3012").font(.subheadline.bold())
                    Text(account.accountOffline ? CloudAccountSummary.offline : account.user?.planName ?? "3012 Cloud").font(.caption).foregroundColor(.secondary)
                }.lineLimit(1)
                Spacer()
                Image(systemName: "chevron.forward").font(.caption)
            }.padding(10).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showing) { CloudUsageView(account: account) }
    }
}

private struct CloudUsageView: View {
    @ObservedObject var account: CloudAccountService
    @Environment(\.dismiss) private var dismiss
    @State private var confirm = false
    @State private var history: [CloudUsageRecord]?
    @State private var failed = false
    @State private var refreshing = false

    var body: some View {
        NavigationView {
            List {
                Section {
                    CloudAccountSummary(account: account)
                    portal("/pricing", L10n.tr("Gói dịch vụ", "Plans", zh: "套餐", ja: "プラン", ko: "요금제", ru: "Тарифы", es: "Planes"))
                    portal("/dashboard?tab=billing", L10n.tr("Nạp tiền và giới hạn chi tiêu", "Top up & spending controls"))
                }
                Section(header: Text(L10n.tr("Gần đây", "Recent activity"))) {
                    if let rows = history {
                        if rows.isEmpty { Text(L10n.tr("Chưa có lượt gọi AI.", "No AI requests yet.")) }
                        ForEach(rows) { row in
                            VStack(alignment: .leading) {
                                Text(row.model_id).font(.subheadline.weight(.medium)).lineLimit(2).truncationMode(.middle)
                                Text(row.summary).font(.caption).foregroundColor(.secondary)
                            }
                        }
                    } else if failed {
                        Text(L10n.tr("Không tải được lịch sử.", "Could not fetch usage."))
                        Button(L10n.tr("Thử lại", "Retry", zh: "重试", ja: "再試行", ko: "다시 시도", ru: "Повторить", es: "Reintentar")) {
                            Task { await reload() }
                        }
                    } else { ProgressView().frame(maxWidth: .infinity, minHeight: 44) }
                    portal("/dashboard?tab=usage", L10n.tr("Lịch sử sử dụng", "Usage history"))
                }
                Section {
                    portal("/dashboard?tab=keys", "API Keys")
                    portal("/dashboard#devices", L10n.tr("Thiết bị và bảo mật", "Devices & security"))
                    Button(L10n.tr("Đăng xuất", "Sign out"), role: .destructive) { confirm = true }
                }
            }
            .refreshable { await reload() }
            .task { await reload() }
            .navigationTitle(L10n.tr("Tài khoản", "Account"))
            .toolbar { Button(L10n.tr("Xong", "Done")) { dismiss() } }
            .confirmationDialog(L10n.tr("Đăng xuất khỏi thiết bị này?", "Sign out of this device?"), isPresented: $confirm) {
                Button(L10n.tr("Đăng xuất", "Sign out"), role: .destructive) {
                    dismiss()
                    Task { await account.signOut() }
                }
            }
        }.navigationViewStyle(.stack)
    }

    @MainActor private func reload() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        failed = false
        _ = await account.refreshAccountAndQuota(silent: true)
        history = await account.recentUsage()
        failed = history == nil
    }

    @ViewBuilder private func portal(_ path: String, _ title: String) -> some View {
        if let url = CloudAccountCore.webPortalURL(path: path) {
            Link(destination: url) {
                HStack { Text(title); Spacer(); Image(systemName: "arrow.up.right") }
            }
        }
    }
}

// Both account entry points use the same units and freshness rules.
struct CloudAccountSummary: View {
    @ObservedObject var account: CloudAccountService

    static var offline: String {
        L10n.tr("Ngoại tuyến", "Offline", zh: "离线", ja: "オフライン", ko: "오프라인", ru: "Нет сети", es: "Sin conexión")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let user = account.user {
                HStack(alignment: .top, spacing: 12) {
                    CloudProfileAvatar(address: user.avatarURL)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(user.displayName).font(.headline)
                        Text("@\(user.username) · \(user.planName)").font(.subheadline)
                        Text(user.email).font(.footnote).foregroundColor(.secondary).textSelection(.enabled)
                    }.fixedSize(horizontal: false, vertical: true)
                }
                if account.hasPriorityBuildAccess {
                    Label(L10n.tr("Biên dịch Pro", "Pro Build"), systemImage: "bolt.fill").font(.caption.weight(.medium))
                }
            }
            Divider()
            if account.accountOffline {
                Label(Self.offline, systemImage: "icloud.slash").foregroundColor(.secondary)
            }
            if let q = account.quota {
                if !account.quotaCurrent || account.accountOffline {
                    Label(L10n.tr("Dữ liệu đã lưu", "Cached usage", zh: "缓存用量", ja: "保存済みの使用量", ko: "저장된 사용량", ru: "Сохранённые данные", es: "Uso guardado"), systemImage: "clock")
                        .foregroundColor(.secondary).font(.footnote)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("Ví Credit", "Credit")).font(.subheadline).foregroundColor(.secondary)
                    Text(q.formattedCreditUSD).font(.title2.weight(.semibold)).monospacedDigit()
                }
                meter(L10n.tr("Lượt AI hôm nay", "Daily AI Requests"), used: q.dayRequestsUsed, limit: q.dailyRequestsLimit)
                if q.dailyRequestsLimit > 0 {
                    Text(L10n.tr("Còn lại", "Remaining", zh: "剩余", ja: "残り", ko: "남음", ru: "Осталось", es: "Restantes") + " · " + q.dayRequestsRemaining.formatted())
                        .font(.footnote).foregroundColor(.secondary)
                }
                meter(L10n.tr("Token trọng số hôm nay", "Daily Weighted Tokens"), used: q.dayTokensUsed, limit: q.dailyTokensLimit)
                meter(L10n.tr("Lượt gọi trong 30 ngày", "Requests in 30 days"), used: q.monthRequestsUsed, limit: q.monthlyRequestsLimit)
                if q.monthlyTokensLimit > 0 {
                    meter(L10n.tr("Token trong 30 ngày", "Tokens in 30 days", zh: "30 天令牌", ja: "30 日間のトークン", ko: "30일 토큰", ru: "Токены за 30 дней", es: "Tokens en 30 días"), used: q.monthTokensUsed, limit: q.monthlyTokensLimit)
                }
                if let date = account.lastSyncedAt {
                    Label(date.formatted(date: .abbreviated, time: .shortened), systemImage: "arrow.clockwise")
                        .font(.footnote).foregroundColor(.secondary)
                }
            } else if account.isLoading {
                ProgressView()
            } else {
                if let user = account.user {
                    Text(user.formattedCreditUSD).font(.title2.weight(.medium)).monospacedDigit()
                }
                Text(L10n.tr("Chưa cập nhật hạn mức", "Usage unavailable")).foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 6)
    }

    private func meter(_ title: String, used: Int, limit: Int) -> some View {
        let ratio = limit > 0 ? min(1, max(0, Double(used) / Double(limit))) : 0
        return VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.subheadline).foregroundColor(.secondary)
            Text(limit > 0 ? "\(used.formatted()) / \(limit.formatted())" : used.formatted())
                .font(.body.weight(.medium)).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            if limit > 0 {
                ProgressView(value: ratio).tint(ratio >= 0.85 ? .orange : .primary)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
