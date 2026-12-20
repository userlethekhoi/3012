import Darwin
import Foundation
import SwiftUI
import UIKit

extension GitProStudioSheet {
    // MARK: - Tab 3: Live Pair-Coding Room (#19)

    func refreshPairQRCodeCache() {
        guard let urlStr = liveServer.shareablePairURLString, !urlStr.isEmpty else {
            cachedPairQRURL = ""
            cachedPairQRImage = nil
            return
        }
        if cachedPairQRURL != urlStr {
            cachedPairQRURL = urlStr
            cachedPairQRImage = LiveServerService.generateQRCodeImage(from: urlStr)
        }
    }

    @ViewBuilder
    var livePairCodingTab: some View {
        let activeTab = workspace.activeTab
        let activeValidated = activeValidatedWorkspaceFile
        let isSensitiveActive = isActiveTabSensitiveOrSymlink
        let isTabRestricted = (activeTab?.isReadOnlyLargeFile ?? false) || (activeTab?.requiresDiskReview ?? false)
        let isTabOversized = (activeTab?.content.utf8.count ?? 0) > PairRoomStore.maxContentUTF8Bytes

        Form {
            Section {
                HStack {
                    Label(preferences.tr("Tệp hiện tại", "Active File"), systemImage: "doc.text")
                    Spacer()
                    Text(activeStrictRelativePath ?? preferences.tr("Ngoài workspace / Chưa mở", "None / Outside Workspace"))
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                TextField(preferences.tr("Tên hiển thị của bạn (Host)", "Your Host Display Name"), text: $hostDisplayName)
                    .font(.system(size: 14))

                Toggle(isOn: $collabService.pairAutoSyncEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preferences.tr("Đồng bộ trực tiếp vào trình soạn thảo", "Sync Peer Edits to Editor"))
                            .font(.system(size: 14, weight: .medium))
                        Text(preferences.tr(
                            "Chỉ áp dụng khi đúng tệp & workspace chuẩn hóa và không có Checkpoint đang chạy.",
                            "Applies only when canonical active file & workspace match and no checkpoint is running."
                        ))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    }
                }
                .tint(.green)
            } header: {
                Text(preferences.tr("Cấu hình phòng Live Pair-Coding", "Live Pair-Coding Configuration"))
            }

            if isSensitiveActive {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .foregroundColor(.red)
                        Text(preferences.tr(
                            "SecretGuard chặn chia sẻ tệp nhạy cảm hoặc symlink qua phòng Pair-Coding.",
                            "SecretGuard blocks starting a Pair-Coding room on a sensitive file or symbolic link."
                        ))
                        .font(.caption)
                        .foregroundColor(.red)
                    }
                }
            } else if isTabRestricted || isTabOversized {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Text(isTabOversized
                             ? preferences.tr("Tệp vượt giới hạn 512 KiB của phòng Live Pair-Coding.", "File exceeds the 512 KiB Live Pair-Coding limit.")
                             : preferences.tr("Tệp đang chỉ đọc cỡ lớn hoặc chờ duyệt khôi phục.", "Active tab is read-only or requires disk review."))
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                }
            }

            if let snap = liveServer.activePairSnapshot, liveServer.pairRoomStore.isActive {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(preferences.tr("Mã phòng", "Room Code"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Text(snap.roomCode)
                                .font(.system(size: 22, weight: .bold, design: .monospaced))
                                .foregroundColor(.green)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 3) {
                            Text("rev #\(snap.revision)")
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.blue.opacity(0.16))
                                .foregroundColor(.blue)
                                .clipShape(Capsule())
                            Text(L10n.tr("bởi \(snap.updatedBy)", "by {0}", values: ["\(snap.updatedBy)"]))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }

                    if let pairURL = liveServer.shareablePairURLString {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(pairURL)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundColor(.blue)
                                .textSelection(.enabled)

                            HStack(spacing: 8) {
                                Button {
                                    UIPasteboard.general.string = pairURL
                                    actionNotice = preferences.tr("Đã copy link phòng Pair-Coding.", "Copied Pair-Coding room URL.")
                                } label: {
                                    Label(preferences.tr("Copy Link", "Copy Link"), systemImage: "doc.on.doc")
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)

                                Button {
                                    pushValidatedHostBufferToActiveRoom()
                                } label: {
                                    Label(preferences.tr("Đẩy Code", "Push Buffer"), systemImage: "square.and.arrow.up")
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }

                        if let qr = cachedPairQRImage {
                            HStack {
                                Spacer()
                                VStack(spacing: 4) {
                                    Image(uiImage: qr)
                                        .interpolation(.none)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 148, height: 148)
                                        .padding(8)
                                        .background(Color.white)
                                        .cornerRadius(12)
                                    Text(preferences.tr("Quét QR từ trình duyệt máy khác trên cùng Wi-Fi", "Scan QR from another browser on same Wi-Fi"))
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 4)
                        }
                    }

                    Button(role: .destructive) {
                        liveServer.stopPairCodingRoom()
                        refreshPairQRCodeCache()
                        actionNotice = preferences.tr("Đã đóng phòng Pair-Coding và thu hồi token.", "Stopped Pair-Coding room and revoked session token.")
                    } label: {
                        HStack {
                            Spacer()
                            Label(preferences.tr("Dừng phòng & Thu hồi Token", "Stop Room & Revoke Token"), systemImage: "stop.fill")
                                .font(.system(size: 14, weight: .semibold))
                            Spacer()
                        }
                    }
                } header: {
                    Text(preferences.tr("Phòng đang hoạt động", "Active Room"))
                }

                Section {
                    if snap.peers.isEmpty {
                        Text(preferences.tr("Chưa có cộng tác viên nào kết nối. Hãy chia sẻ link hoặc mã QR ở trên.", "No peers connected yet. Share the URL or QR code above."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(snap.peers) { peer in
                            HStack {
                                Image(systemName: "person.2.fill")
                                    .foregroundColor(.green)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(peer.displayName)
                                        .font(.system(size: 13.5, weight: .semibold))
                                    Text(L10n.tr("Dòng \(peer.cursorLine) : Cột \(peer.cursorColumn)", "Ln {0} : Col {1}", values: ["\(peer.cursorLine)", "\(peer.cursorColumn)"]))
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Text(formatShortDate(peer.lastSeen))
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                } header: {
                    Text(preferences.tr("Cộng tác viên (\(snap.peers.count))", "Active Peers ({0})", values: ["\(snap.peers.count)"]))
                }
            } else {
                Section {
                    Button {
                        startPairRoomForActiveFile()
                    } label: {
                        HStack {
                            Spacer()
                            Label(preferences.tr("Mở phòng Live Pair-Coding", "Start Live Pair-Coding Room"), systemImage: "play.fill")
                                .font(.system(size: 14.5, weight: .semibold))
                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                    .disabled(activeValidated == nil || isSensitiveActive || isTabRestricted || isTabOversized)
                } footer: {
                    Text(preferences.tr(
                        "Khởi động Live Server cùng liên kết LAN kèm token phiên 128-bit và đồng bộ lạc quan chống ghi đè (Optimistic CAS).",
                        "Starts Live Server with LAN sharing, a 128-bit session token, and optimistic revision CAS conflict protection."
                    ))
                }
            }
        }
    }

    private func startPairRoomForActiveFile() {
        guard let tab = workspace.activeTab else {
            errorNotice = preferences.tr("Hãy mở một tệp trước khi mở phòng Pair-Coding.", "Open a file before starting a Pair-Coding room.")
            return
        }
        if let snap = collabService.startLivePairSession(
            for: tab,
            hostName: hostDisplayName,
            workspace: workspace,
            liveServer: liveServer,
            preferences: preferences
        ) {
            refreshPairQRCodeCache()
            errorNotice = nil
            actionNotice = preferences.tr(
                "Đã mở phòng \(snap.roomCode) cho \(snap.filePath).",
                "Started room {0} for {1}.", values: ["\(snap.roomCode)", "\(snap.filePath)"])
        }
    }

    private func pushValidatedHostBufferToActiveRoom() {
        guard liveServer.pairRoomStore.isActive,
              let expectedRoot = liveServer.activePairWorkspaceRootCanon,
              let expectedFile = liveServer.activePairFileCanon else {
            errorNotice = preferences.tr("Không có phòng Pair-Coding đang hoạt động.", "No active Pair-Coding room.")
            return
        }
        guard WorkspaceManager.canonicalPath(workspace.rootURL) == expectedRoot else {
            errorNotice = preferences.tr("Workspace hiện tại không khớp phòng Pair-Coding.", "Current workspace does not match the active Pair-Coding room.")
            return
        }
        guard let tab = workspace.activeTab else {
            errorNotice = preferences.tr("Chưa mở tệp nào trong trình soạn thảo.", "No active editor tab open.")
            return
        }
        guard !tab.isReadOnlyLargeFile, !tab.requiresDiskReview else {
            errorNotice = preferences.tr("Tệp đang chỉ đọc hoặc chờ duyệt khôi phục.", "Active tab is read-only or requires disk review.")
            return
        }
        guard tab.content.utf8.count <= PairRoomStore.maxContentUTF8Bytes else {
            errorNotice = preferences.tr("Tệp vượt giới hạn 512 KiB của phòng Live Pair-Coding.", "File exceeds the 512 KiB Live Pair-Coding limit.")
            return
        }
        guard let validated = GitHubGistAndCollabService.validatedWorkspaceFile(tab.fileURL, in: workspace),
              validated.canonicalPath == expectedFile else {
            errorNotice = preferences.tr(
                "Tệp đang mở không khớp tệp của phòng Pair-Coding (hoặc bị SecretGuard chặn).",
                "Active tab does not match the active Pair-Coding room's canonical file (or is blocked by SecretGuard)."
            )
            return
        }
        liveServer.pushHostPairContent(
            content: tab.content,
            filePath: validated.relativePath,
            hostName: hostDisplayName
        )
        errorNotice = nil
        actionNotice = preferences.tr("Đã đẩy nội dung mới nhất lên phòng.", "Pushed latest editor buffer to room.")
    }
}
