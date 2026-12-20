import SwiftUI
import UIKit

public struct LiveServerShareSheet: View {
    @ObservedObject var liveServer: LiveServerService
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var preferences: EditorPreferences
    @Environment(\.dismiss) private var dismiss

    @State private var copiedLinkNotice: String? = nil
    @State private var cachedQRURL: String? = nil
    @State private var cachedQRImage: UIImage? = nil

    public init(
        liveServer: LiveServerService,
        workspace: WorkspaceManager,
        preferences: EditorPreferences
    ) {
        self.liveServer = liveServer
        self.workspace = workspace
        self.preferences = preferences
    }

    public var body: some View {
        CompatibleNavigationContainer {
            Form {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "network").font(.title2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(workspace.workspaceDisplayName).font(.headline)
                                .lineLimit(2).truncationMode(.middle)
                            Text("127.0.0.1:\(liveServer.port)").font(.footnote.monospaced())
                                .foregroundColor(.secondary).textSelection(.enabled)
                        }
                    }
                }

                Section {
                    Toggle(isOn: $liveServer.isShareLinkEnabled) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(preferences.tr("Cho phép người khác xem Preview", "Allow Others to View Live Preview"))
                                .font(.body.weight(.medium))
                            Text(liveServer.isShareLinkEnabled
                                 ? preferences.tr("ĐANG MỞ — Ai có link (& PIN nếu đặt) đều xem được.", "LIVE — Shared link is active.")
                                 : preferences.tr("ĐANG TẮT — Mọi IP ngoài bị chặn (403 Forbidden).", "OFF — External viewers blocked immediately (403)."))
                                .font(.caption)
                                .foregroundColor(liveServer.isShareLinkEnabled ? .green : .secondary)
                        }
                    }
                    .tint(.accentColor)

                    if liveServer.isShareLinkEnabled {
                        HStack {
                            Label(preferences.tr("Khách đang xem", "Active Viewers"), systemImage: "person.2.fill")
                            Spacer()
                            Text("\(liveServer.sharedViewerCount)")
                                .font(.body.weight(.semibold)).monospacedDigit()
                        }
                    }
                } header: {
                    Text("Live Server :\(liveServer.port)")
                }

                // Local Wi-Fi LAN Share Link + QR Code
                if liveServer.isShareLinkEnabled {
                    Section(preferences.tr("Link Wi-Fi cùng mạng (Có cổng :\(liveServer.port))", "Same-WiFi Share Link (with Port :{0})", values: ["\(liveServer.port)"])) {
                        if let lanURL = liveServer.shareableLANURLString {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(lanURL)
                                    .font(.system(.callout, design: .monospaced))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                                Button {
                                    UIPasteboard.general.string = lanURL
                                    copiedLinkNotice = preferences.tr("Đã copy link \(lanURL)", "Copied {0}", values: ["\(lanURL)"])
                                } label: {
                                    Label(preferences.tr("Copy", "Copy"), systemImage: "doc.on.doc")
                                        .frame(minHeight: 44)
                                }.buttonStyle(.borderless)
                                if let copiedLinkNotice {
                                    Text(copiedLinkNotice).font(.footnote).foregroundColor(.secondary)
                                }
                            }

                            if cachedQRURL == lanURL, let qr = cachedQRImage {
                                HStack {
                                    Spacer()
                                    VStack(spacing: 6) {
                                        Image(uiImage: qr)
                                            .interpolation(.none)
                                            .resizable()
                                            .scaledToFit()
                                            .frame(maxWidth: 210, maxHeight: 210)
                                            .accessibilityHidden(true)
                                            .padding(14)
                                            .background(Color.white)
                                            .cornerRadius(12)
                                        Text(preferences.tr("Quét mã QR từ điện thoại khác", "Scan QR from another device"))
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(.vertical, 6)
                            }
                        } else {
                            HStack {
                                Text(preferences.tr("Không tìm thấy IP Wi-Fi (hãy bật Wi-Fi)", "No Wi-Fi IP detected"))
                                    .font(.caption)
                                    .foregroundColor(.orange)
                                Spacer()
                                Button(preferences.tr("Quét lại", "Refresh")) {
                                    liveServer.refreshLANAddress()
                                }
                            }
                        }
                    }

                    // Security PIN Gate
                    Section {
                        TextField(preferences.tr("Mã PIN 4 số (để trống = không khóa)", "Optional 4-Digit PIN"), text: $liveServer.sharePinCode)
                            .keyboardType(.numberPad)
                            .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    } header: {
                        Text(preferences.tr("Bảo mật mã PIN khi chia sẻ", "Optional Viewer PIN Lock"))
                    } footer: {
                        Text(preferences.tr(
                            "Bạn luôn xem được trực tiếp trên localhost:\(liveServer.port) mà không cần nhập PIN. Tắt công tắc ở trên bất cứ lúc nào để khóa link ngay lập tức.",
                            "Local 127.0.0.1 owner preview never requires a PIN. Flipping the switch OFF revokes all viewers immediately."
                        ))
                    }

                } else {
                    Section {
                        Text(preferences.tr(
                            "Chỉ riêng bạn xem được tại http://127.0.0.1:\(liveServer.port). Bật công tắc phía trên để lấy Link kèm Port (hoặc QR Code) gửi cho người khác xem bản dựng web của bạn — khi tắt đi mọi kết nối ngoài sẽ bị ngắt ngay.",
                            "Currently restricted to local 127.0.0.1:{0}. Turn sharing ON above to generate a shareable link with port and QR code.", values: ["\(liveServer.port)"]))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    }
                }
            }
            .studioKeyboardDismissToolbar(isVietnamese: preferences.appLanguage == .vietnamese)
            .navigationTitle(preferences.tr("Chia sẻ Live Server", "Share Live Preview"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) { dismiss() }
                }
            }
            .onAppear {
                liveServer.refreshLANAddress()
                if !liveServer.isRunning {
                    liveServer.start(serving: workspace.rootURL, preferredPort: 5500, keepAliveInBackground: preferences.keepServerInBackground)
                }
                refreshQRCodeIfNeeded(for: liveServer.shareableLANURLString)
            }
            .onChange(of: liveServer.isShareLinkEnabled) { _ in copiedLinkNotice = nil }
            .onChange(of: liveServer.shareableLANURLString) { newURL in
                copiedLinkNotice = nil
                refreshQRCodeIfNeeded(for: newURL)
            }
        }
    }

    private func refreshQRCodeIfNeeded(for url: String?) {
        if url == cachedQRURL && (url == nil || cachedQRImage != nil) {
            return
        }
        cachedQRURL = url
        if let url, !url.isEmpty {
            cachedQRImage = LiveServerService.generateQRCodeImage(from: url)
        } else {
            cachedQRImage = nil
        }
    }
}
