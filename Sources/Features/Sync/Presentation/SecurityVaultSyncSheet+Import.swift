import Darwin
import Foundation
import SwiftUI
import UIKit

extension SecurityVaultSyncSheet {
    // MARK: - Actions: Tab 3 Cross-Device Settings Sync (#34)

    func generateSyncBundleExport() {
        let rawMap = readCandidateDefaultsMapForExport()
        let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "9.19.0"
        let (bundle, scrubbedCount) = CrossDeviceSyncCore.exportBundle(
            from: rawMap,
            appVersion: appVersion
        )
        guard let json = CrossDeviceSyncCore.encodeBundleJSON(bundle) else {
            errorNotice = L10n.tr("Không thể mã hóa gói JSON đồng bộ.", "Failed to encode Sync Bundle JSON.")
            return
        }
        exportedJSON = json
        exportedKeyCount = bundle.settings.count
        exportedScrubbedCount = scrubbedCount
        errorNotice = nil
        actionNotice = L10n.tr(
            "Đã tạo gói Sync (\(bundle.settings.count) cài đặt, lọc bỏ \(scrubbedCount) mục).",
            "Generated Sync Bundle ({0} settings, {1} scrubbed).", values: ["\(bundle.settings.count)", "\(scrubbedCount)"])
    }

    func validateAndPreviewImportBundle() {
        guard let decoded = CrossDeviceSyncCore.decodeRawBundleWithRejectionReport(importJSONInput) else {
            pendingImportBundle = nil
            pendingImportMerge = nil
            pendingImportRejectedKeys = []
            errorNotice = L10n.tr(
                "JSON không hợp lệ, vượt quá 256 KiB hoặc schemaVersion không được hỗ trợ.",
                "Invalid Sync Bundle JSON, exceeds 256 KiB, or unsupported schemaVersion."
            )
            return
        }
        let currentAllowed = readCurrentAllowlistedDefaultsMap()
        let merge = CrossDeviceSyncCore.computeMerge(current: currentAllowed, incoming: decoded.bundle)
        let combinedRejected = Array(Set(decoded.rejectedKeys).union(merge.rejectedKeys)).sorted()

        pendingImportBundle = decoded.bundle
        pendingImportMerge = merge
        pendingImportRejectedKeys = combinedRejected
        errorNotice = nil
        actionNotice = L10n.tr(
            "Xem trước Diff: +\(merge.addedKeys.count) mới, ~\(merge.updatedKeys.count) đổi, \(combinedRejected.count) bị từ chối.",
            "Diff preview ready: +{0} added, ~{1} updated, {2} rejected.", values: ["\(merge.addedKeys.count)", "\(merge.updatedKeys.count)", "\(combinedRejected.count)"])
    }

    func applyPendingSyncBundle() {
        guard let merge = pendingImportMerge else { return }
        let defaults = UserDefaults.standard
        let keysToWrite = merge.addedKeys + merge.updatedKeys
        var appliedCount = 0

        for key in keysToWrite {
            guard CrossDeviceSyncCore.allowedNonSecretKeys.contains(key),
                  !CrossDeviceSyncCore.isForbiddenSecretKey(key),
                  let rawValue = merge.mergedValues[key],
                  CrossDeviceSyncCore.isValidTypedSyncValue(rawValue, forKey: key),
                  CrossDeviceSyncCore.isSafeSyncValue(rawValue),
                  let valueType = CrossDeviceSyncCore.allowedKeyTypes[key] else {
                continue
            }
            switch valueType {
            case .string:
                defaults.set(rawValue, forKey: key)
                appliedCount += 1
            case .bool:
                if rawValue == "true" {
                    defaults.set(true, forKey: key)
                    appliedCount += 1
                } else if rawValue == "false" {
                    defaults.set(false, forKey: key)
                    appliedCount += 1
                }
            case .int:
                if let intVal = Int(rawValue) {
                    defaults.set(intVal, forKey: key)
                    appliedCount += 1
                }
            case .double:
                if let doubleVal = Double(rawValue), doubleVal.isFinite {
                    defaults.set(doubleVal, forKey: key)
                    appliedCount += 1
                }
            }
        }

        vaultService.reloadPreferencesFromDefaults()
        NotificationCenter.default.post(name: .editorPreferencesDidSync, object: nil)
        pendingImportBundle = nil
        pendingImportMerge = nil
        pendingImportRejectedKeys = []
        errorNotice = nil
        actionNotice = L10n.tr(
            "Đã áp dụng và đồng bộ trực tiếp \(appliedCount) cài đặt không chứa bí mật.",
            "Applied and live-reloaded {0} validated non-secret preferences.", values: ["\(appliedCount)"])
    }

    private func readCurrentAllowlistedDefaultsMap() -> [String: String] {
        let defaults = UserDefaults.standard
        var map: [String: String] = [:]
        for (key, valueType) in CrossDeviceSyncCore.allowedKeyTypes {
            guard defaults.object(forKey: key) != nil else { continue }
            switch valueType {
            case .string:
                if let s = defaults.string(forKey: key) {
                    map[key] = s
                }
            case .bool:
                if let b = defaults.object(forKey: key) as? Bool {
                    map[key] = b ? "true" : "false"
                }
            case .int:
                if let i = defaults.object(forKey: key) as? Int {
                    map[key] = String(i)
                }
            case .double:
                if let d = defaults.object(forKey: key) as? Double, d.isFinite {
                    map[key] = String(d)
                }
            }
        }
        return map
    }

    private func readCandidateDefaultsMapForExport() -> [String: String] {
        var map = readCurrentAllowlistedDefaultsMap()
        let rep = UserDefaults.standard.dictionaryRepresentation()
        for (key, value) in rep where key.hasPrefix("3012.") {
            if map[key] != nil { continue }
            if let str = value as? String {
                map[key] = str
            } else if let num = value as? NSNumber {
                map[key] = num.stringValue
            }
        }
        return map
    }

    // MARK: - Shared UI Helpers

    func severitySummaryPill(title: String, count: Int, color: Color) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
            Text("\(count)")
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.15))
        .foregroundColor(color)
        .cornerRadius(6)
    }

    func secretSeverityColor(_ severity: SecretSeverity) -> Color {
        switch severity {
        case .critical: return .red
        case .high: return .orange
        case .medium: return Color(red: 0.78, green: 0.54, blue: 0.0)
        }
    }

    func vulnerabilitySeverityColor(_ severity: VulnerabilitySeverity) -> Color {
        switch severity {
        case .critical: return .red
        case .high: return .orange
        case .medium: return Color(red: 0.78, green: 0.54, blue: 0.0)
        case .low: return .blue
        case .unknown: return .secondary
        }
    }

    @ViewBuilder
    func bannerRow(text: String, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundColor(isError ? .red : .green)
                .font(.system(size: 12))
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(isError ? .red : .primary)
                .lineLimit(2)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background((isError ? Color.red : Color.green).opacity(0.12))
    }
}
