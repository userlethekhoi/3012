import Darwin
import Foundation
import Network
import SwiftUI
import UIKit

extension DevOpsCloudStudioSheet {
    // MARK: - TAB 5: Net, JWT, Cron & Crypto Utility Belt (#30)

    var netCryptoBeltTabView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // 1. Live TCP Port Probe (Network.framework)
                VStack(alignment: .leading, spacing: 10) {
                    Label(L10n.tr("Kiểm tra Cổng TCP Trực tiếp", "Live TCP Port Probe"), systemImage: "network")
                        .font(.system(size: 13.5, weight: .bold))

                    HStack(spacing: 8) {
                        TextField("1.1.1.1", text: $tcpHostInput)
                            .font(.system(size: 12.5, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                        TextField("443", text: $tcpPortInput)
                            .font(.system(size: 12.5, design: .monospaced))
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 72)

                        if isProbingTCP {
                            Button(role: .destructive) {
                                cancelTCPProbe()
                            } label: {
                                Text(L10n.tr("Hủy", "Cancel"))
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .buttonStyle(.bordered)
                        } else {
                            Button {
                                startTCPProbe()
                            } label: {
                                Text(L10n.tr("Thăm dò", "Probe"))
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }

                    if !tcpProbeResultText.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: tcpProbeIsReachable == true ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundColor(tcpProbeIsReachable == true ? .green : .red)
                            Text(tcpProbeResultText)
                                .font(.system(size: 12, design: .monospaced))
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // 2. JWT Inspector
                VStack(alignment: .leading, spacing: 8) {
                    Label(L10n.tr("Kiểm tra JWT", "JWT Inspector"), systemImage: "key.fill")
                        .font(.system(size: 13.5, weight: .bold))

                    TextEditor(text: $jwtInput)
                        .font(.system(size: 11.5, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .frame(minHeight: 64, maxHeight: 96)
                        .padding(6)
                        .background(Color(uiColor: .tertiarySystemBackground))
                        .cornerRadius(8)

                    HStack {
                        Button(L10n.tr("Giải mã JWT", "Decode JWT")) {
                            decodeCurrentJWT()
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .buttonStyle(.borderedProminent)

                        if let err = jwtError {
                            Text(err)
                                .font(.system(size: 11.5))
                                .foregroundColor(.red)
                        }
                        Spacer()
                    }

                    if let parts = jwtDecoded {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                if let alg = parts.alg {
                                    Text("alg: \(alg)")
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.15))
                                        .cornerRadius(5)
                                }
                                if parts.exp != nil {
                                    Text(parts.isExpired ? "EXPIRED" : "VALID")
                                        .font(.system(size: 10.5, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .foregroundColor(parts.isExpired ? .red : .green)
                                        .background((parts.isExpired ? Color.red : Color.green).opacity(0.16))
                                        .cornerRadius(5)
                                }
                                if let rem = parts.remainingSeconds {
                                    Text("\(rem)s")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                            }

                            Text(L10n.tr("Tiêu đề", "Header"))
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(.secondary)
                            Text(parts.headerJSON)
                                .font(.system(size: 11, design: .monospaced))
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(uiColor: .tertiarySystemBackground))
                                .cornerRadius(8)

                            HStack {
                                Text(L10n.tr("Dữ liệu", "Payload"))
                                    .font(.system(size: 11.5, weight: .bold))
                                    .foregroundColor(.secondary)
                                Spacer()
                                Button {
                                    copyToClipboard(parts.payloadJSON, label: "JWT Payload")
                                } label: {
                                    Label(L10n.tr("Chép", "Copy"), systemImage: "doc.on.doc")
                                        .font(.system(size: 11))
                                }
                            }
                            Text(parts.payloadJSON)
                                .font(.system(size: 11, design: .monospaced))
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(uiColor: .tertiarySystemBackground))
                                .cornerRadius(8)
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // 3. Cron Expression Humanizer
                VStack(alignment: .leading, spacing: 8) {
                    Label(L10n.tr("Diễn giải lịch Cron (5 trường)", "Cron Humanizer (5-field)"), systemImage: "clock.fill")
                        .font(.system(size: 13.5, weight: .bold))

                    TextField("*/15 * * * *", text: $cronInput)
                        .font(.system(size: 13, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .textFieldStyle(.roundedBorder)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(DevOpsCloudStudioSheet.cronPresets, id: \.self) { preset in
                                Button(preset) {
                                    cronInput = preset
                                }
                                .font(.system(size: 11, design: .monospaced))
                                .buttonStyle(.bordered)
                            }
                        }
                    }

                    Text(cronIsValid
                         ? cronExplanation
                         : L10n.tr("Biểu thức Cron 5 trường không hợp lệ.", "Invalid 5-field cron expression."))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(cronIsValid ? .primary : .red)
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // 4. Crypto & Encoding Transformer
                VStack(alignment: .leading, spacing: 8) {
                    Label("Base64 / URL / Hex / SHA-256 / UUID", systemImage: "wrench.and.screwdriver.fill")
                        .font(.system(size: 13.5, weight: .bold))

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(TransformMode.allCases) { mode in
                                let active = cryptoMode == mode
                                Button(mode.rawValue) {
                                    cryptoMode = mode
                                }
                                .font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .foregroundColor(active ? .white : .primary)
                                .background(
                                    Capsule()
                                        .fill(active ? Color.accentColor : Color(uiColor: .tertiarySystemFill))
                                )
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    TextField(L10n.tr("Nhập văn bản…", "Input text..."), text: $cryptoInput)
                        .font(.system(size: 12.5, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .textFieldStyle(.roundedBorder)

                    HStack {
                        Button(L10n.tr("Chuyển đổi", "Transform")) {
                            runCryptoTransform()
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .buttonStyle(.borderedProminent)

                        Spacer()

                        if !cryptoOutput.isEmpty {
                            Button {
                                copyToClipboard(cryptoOutput, label: cryptoMode.rawValue)
                            } label: {
                                Label(L10n.tr("Chép", "Copy"), systemImage: "doc.on.doc")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    if !cryptoOutput.isEmpty {
                        Text(cryptoOutput)
                            .font(.system(size: 11.5, design: .monospaced))
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(uiColor: .tertiarySystemBackground))
                            .cornerRadius(8)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // 5. QR Code Generator (Cached in @State, NEVER generated inside body!)
                VStack(alignment: .leading, spacing: 10) {
                    Label(L10n.tr("Tạo Mã QR", "QR Code Generator"), systemImage: "qrcode")
                        .font(.system(size: 13.5, weight: .bold))

                    HStack(spacing: 8) {
                        TextField(L10n.tr("URL hoặc dữ liệu…", "URL or payload..."), text: $qrInputText)
                            .font(.system(size: 12.5, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                        Button(L10n.tr("Tạo QR", "Generate")) {
                            generateCachedQRCode()
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .buttonStyle(.borderedProminent)
                    }

                    if let qrImage = generatedQRImage {
                        HStack {
                            Spacer()
                            Image(uiImage: qrImage)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 170, height: 170)
                                .padding(10)
                                .background(Color.white)
                                .cornerRadius(12)
                            Spacer()
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)
            }
            .padding(12)
        }
    }

    private func startTCPProbe() {
        let host = tcpHostInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard NetCryptoUtilityCore.isValidTCPProbeHost(host),
              let portInt = Int(tcpPortInput.trimmingCharacters(in: .whitespacesAndNewlines)),
              NetCryptoUtilityCore.isValidPort(portInt),
              let portU16 = UInt16(exactly: portInt) else {
            tcpProbeIsReachable = false
            tcpProbeResultText = L10n.tr("Host hoặc cổng TCP (1-65535) không hợp lệ.", "Invalid host or TCP port (1-65535).")
            return
        }

        cancelTCPProbe()
        tcpProbeRunID &+= 1
        let runID = tcpProbeRunID
        let capturedRoot = workspace.rootURL.standardizedFileURL
        let controller = TCPProbeController()
        activeTCPProbeController = controller
        isProbingTCP = true
        tcpProbeIsReachable = nil
        tcpProbeResultText = ""

        tcpProbeTask = Task {
            let outcome = await controller.probe(host: host, port: portU16, timeoutSeconds: 4.0)
            guard !Task.isCancelled, runID == tcpProbeRunID, capturedRoot == workspace.rootURL.standardizedFileURL else {
                return
            }
            tcpProbeTask = nil
            activeTCPProbeController = nil
            isProbingTCP = false
            switch outcome {
            case .reachable(let latencyMs):
                tcpProbeIsReachable = true
                tcpProbeResultText = "OPEN \(host):\(portInt) (\(latencyMs) ms)"
            case .failed(let reason, let latencyMs):
                tcpProbeIsReachable = false
                tcpProbeResultText = "CLOSED/FAILED (\(latencyMs) ms): \(reason)"
            case .timedOut:
                tcpProbeIsReachable = false
                tcpProbeResultText = "TIMEOUT after 4.0s (\(host):\(portInt))"
            case .cancelled:
                tcpProbeIsReachable = nil
                tcpProbeResultText = L10n.tr("Đã hủy kiểm tra TCP.", "TCP probe cancelled.")
            }
        }
    }

    private func decodeCurrentJWT() {
        let trimmed = jwtInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            jwtDecoded = nil
            jwtError = L10n.tr("Vui lòng dán chuỗi JWT.", "Please paste a JWT token.")
            return
        }
        if let parts = NetCryptoUtilityCore.decodeJWT(trimmed) {
            jwtDecoded = parts
            jwtError = nil
        } else {
            jwtDecoded = nil
            jwtError = L10n.tr("Chuỗi JWT không hợp lệ.", "Invalid JWT structure or Base64URL JSON.")
        }
    }

    func updateCronExplanation(_ expression: String) {
        if let explained = NetCryptoUtilityCore.explainCron(expression) {
            cronExplanation = explained
            cronIsValid = true
        } else {
            cronExplanation = ""
            cronIsValid = false
        }
    }

    func runCryptoTransform() {
        switch cryptoMode {
        case .base64Encode:
            cryptoOutput = NetCryptoUtilityCore.base64Encode(cryptoInput)
        case .base64Decode:
            cryptoOutput = NetCryptoUtilityCore.base64Decode(cryptoInput) ?? "[Invalid Base64]"
        case .base64URLEncode:
            cryptoOutput = NetCryptoUtilityCore.base64URLEncode(cryptoInput)
        case .base64URLDecode:
            cryptoOutput = NetCryptoUtilityCore.base64URLDecode(cryptoInput) ?? "[Invalid Base64URL]"
        case .urlEncode:
            cryptoOutput = NetCryptoUtilityCore.urlPercentEncode(cryptoInput)
        case .urlDecode:
            cryptoOutput = NetCryptoUtilityCore.urlPercentDecode(cryptoInput) ?? "[Invalid URL Encoding]"
        case .hexEncode:
            cryptoOutput = NetCryptoUtilityCore.hexEncode(cryptoInput)
        case .hexDecode:
            cryptoOutput = NetCryptoUtilityCore.hexDecode(cryptoInput) ?? "[Invalid Hex]"
        case .sha256:
            cryptoOutput = NetCryptoUtilityCore.sha256Hex(cryptoInput)
        case .uuidv4:
            cryptoOutput = NetCryptoUtilityCore.generateUUIDv4()
        }
    }

    private func generateCachedQRCode() {
        let trimmed = qrInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            generatedQRImage = nil
            errorNotice = L10n.tr("Nhập nội dung để tạo mã QR.", "Enter text to generate a QR code.")
            return
        }
        generatedQRImage = LiveServerService.generateQRCodeImage(from: trimmed)
        errorNotice = nil
    }

    static func computeDBColumnWidths(columns: [String], rows: ArraySlice<[String]>) -> [CGFloat] {
        var maxChars = columns.map { $0.count }
        for row in rows {
            for colIdx in 0..<min(row.count, maxChars.count) {
                let cell = row[colIdx]
                let firstLineLen = cell.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first?.count ?? cell.count
                maxChars[colIdx] = max(maxChars[colIdx], firstLineLen)
            }
        }
        return maxChars.map { chars in
            let estimated = CGFloat(chars) * 7.4 + 20.0
            return min(max(estimated, 96.0), 260.0)
        }
    }
}
