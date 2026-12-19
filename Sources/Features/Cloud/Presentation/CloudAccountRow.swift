import SwiftUI

struct CloudAccountRow: View {
    @ObservedObject private var account = CloudAccountService.shared
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "person.crop.circle").font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.user?.username ?? "3012").font(.subheadline.bold())
                    Text(account.accountOffline ? "Offline" : account.user?.planName ?? "Cloud").font(.caption)
                }.lineLimit(1)
                Spacer()
                Image(systemName: "chevron.right").font(.caption)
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

    var body: some View {
        NavigationView {
            List {
                Section {
                    Text(account.user?.displayName ?? "3012").font(.headline)
                    Text(account.user?.email ?? "").foregroundColor(.secondary)
                    portal("/pricing", account.user?.planName ?? "Plan")
                }
                Section(header: Text(L10n.tr("Hạn mức và ví", "Usage & credits"))) {
                    if account.quotaCurrent, let q = account.quota {
                        Text("Credit   " + q.formattedCreditUSD).monospacedDigit()
                        Text(L10n.tr("Token trong 24 giờ", "Tokens in 24 hours") + "   \(q.dayTokensUsed) / \(q.dailyTokensLimit)")
                        if q.dailyTokensLimit > 0 {
                            ProgressView(value: min(1, max(0, q.dayTokenUsedFraction)))
                        }
                        Text(L10n.tr("Lượt gọi trong 30 ngày", "Requests in 30 days") + "   \(q.monthRequestsUsed)")
                    } else {
                        Text(L10n.tr("Chưa cập nhật hạn mức", "Usage unavailable")).foregroundColor(.secondary)
                    }
                    portal("/dashboard?tab=billing", L10n.tr("Nạp tiền và giới hạn chi tiêu", "Top up & spending controls"))
                }
                Section(header: Text(L10n.tr("Gần đây", "Recent activity"))) {
                    if let rows = history {
                        if rows.isEmpty { Text(L10n.tr("Chưa có lượt gọi AI.", "No AI requests yet.")) }
                        ForEach(rows) { row in
                            VStack(alignment: .leading) {
                                Text(row.model_id).lineLimit(1)
                                Text(row.summary).font(.caption).foregroundColor(.secondary)
                            }
                        }
                    } else if failed {
                        Text(L10n.tr("Không tải được lịch sử.", "Could not fetch usage."))
                    } else { ProgressView() }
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
