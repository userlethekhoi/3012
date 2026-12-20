import Darwin
import Foundation
import Network
import SwiftUI
import UIKit

extension DevOpsCloudStudioSheet {
    // MARK: - TAB 2: Multi-DB Studio over SSH (#27)

    var multiDBTabView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                sshConnectionBanner

                // Connection Config
                VStack(alignment: .leading, spacing: 10) {
                    Picker(L10n.tr("Hệ quản trị dữ liệu", "DB Engine"), selection: $dbEngine) {
                        ForEach(DBEngineKind.allCases) { engine in
                            Text(engine.displayName).tag(engine)
                        }
                    }
                    .pickerStyle(.menu)

                    HStack(spacing: 8) {
                        TextField("127.0.0.1", text: $dbHost)
                            .font(.system(size: 12.5, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                        TextField(L10n.tr("Cổng", "Port"), text: $dbPortText)
                            .font(.system(size: 12.5, design: .monospaced))
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 78)
                    }

                    HStack(spacing: 8) {
                        TextField(
                            dbEngine == .redis ? L10n.tr("User (tùy chọn)", "User (optional)") : "Username",
                            text: $dbUsername
                        )
                        .font(.system(size: 12.5, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .textFieldStyle(.roundedBorder)

                        TextField(
                            dbEngine == .redis ? "DB # (0)" : "Database",
                            text: $dbDatabase
                        )
                        .font(.system(size: 12.5, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .textFieldStyle(.roundedBorder)
                    }

                    HStack(spacing: 8) {
                        SecureField(
                            dbHasStoredPassword
                                ? L10n.tr("Mật khẩu đã lưu trong Keychain", "Password saved in Keychain")
                                : L10n.tr("Mật khẩu DB (Keychain)", "DB Password (Keychain)"),
                            text: $dbPasswordInput
                        )
                        .font(.system(size: 12.5, design: .monospaced))
                        .textFieldStyle(.roundedBorder)

                        Button(L10n.tr("Lưu", "Save")) {
                            saveDBPasswordToKeychain()
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .buttonStyle(.bordered)

                        if dbHasStoredPassword {
                            Button(role: .destructive) {
                                clearDBPasswordFromKeychain()
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 12))
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    HStack(spacing: 8) {
                        Button {
                            runDBListTables()
                        } label: {
                            Label(
                                dbEngine == .redis
                                    ? L10n.tr("Quét Keys (SCAN)", "List Keys (SCAN)")
                                    : L10n.tr("Liệt kê Bảng", "List Tables"),
                                systemImage: "list.bullet.rectangle"
                            )
                            .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .disabled(!sshService.isConnected || isRunningDB)

                        Spacer()

                        if isRunningDB {
                            ProgressView().scaleEffect(0.8)
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // Query Editor
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(dbEngine == .redis ? L10n.tr("Lệnh Redis", "Redis Command") : L10n.tr("Trình soạn SQL", "SQL Query"))
                            .font(.system(size: 13, weight: .bold))
                        Spacer()
                        if dbQueryIsMutating {
                            Text(L10n.tr("THAY ĐỔI DỮ LIỆU", "MUTATING"))
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .foregroundColor(.orange)
                                .background(Color.orange.opacity(0.16))
                                .cornerRadius(5)
                        }
                    }

                    TextEditor(text: $dbQueryText)
                        .font(.system(size: 12.5, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .frame(minHeight: 88, maxHeight: 140)
                        .padding(6)
                        .background(Color(uiColor: .tertiarySystemBackground))
                        .cornerRadius(8)

                    HStack {
                        Spacer()
                        Button {
                            submitDBQuery()
                        } label: {
                            Label(L10n.tr("Thực thi", "Execute"), systemImage: "play.fill")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!sshService.isConnected || isRunningDB)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // Result Grid
                if let res = dbResult {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(L10n.tr("Kết quả (\(res.rowCount) dòng)", "Results ({0} rows)", values: ["\(res.rowCount)"]))
                                .font(.system(size: 13, weight: .bold))
                            Spacer()
                            Button {
                                copyToClipboard(res.toTSV(), label: "TSV")
                            } label: {
                                Label(L10n.tr("Sao chép TSV", "Copy TSV"), systemImage: "doc.on.doc")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .buttonStyle(.bordered)
                        }

                        if !res.columns.isEmpty {
                            let visibleRows = res.rows.prefix(200)
                            let columnWidths = DevOpsCloudStudioSheet.computeDBColumnWidths(
                                columns: res.columns,
                                rows: visibleRows
                            )
                            ScrollView(.horizontal, showsIndicators: true) {
                                VStack(alignment: .leading, spacing: 0) {
                                    HStack(spacing: 0) {
                                        ForEach(Array(res.columns.enumerated()), id: \.offset) { colIdx, col in
                                            Text(col)
                                                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                                .lineLimit(1)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 6)
                                                .frame(width: columnWidths[colIdx], alignment: .leading)
                                        }
                                    }
                                    .background(Color.accentColor.opacity(0.14))

                                    ForEach(Array(visibleRows.enumerated()), id: \.offset) { rowIdx, row in
                                        HStack(spacing: 0) {
                                            ForEach(Array(res.columns.indices), id: \.self) { colIdx in
                                                let cell = colIdx < row.count ? row[colIdx] : ""
                                                Text(cell)
                                                    .font(.system(size: 11.5, design: .monospaced))
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 5)
                                                    .frame(width: columnWidths[colIdx], alignment: .leading)
                                                    .lineLimit(2)
                                            }
                                        }
                                        .background(rowIdx % 2 == 0 ? Color.clear : Color(uiColor: .tertiarySystemBackground))
                                    }
                                }
                            }
                            .background(Color(uiColor: .systemBackground))
                            .cornerRadius(8)
                        } else {
                            Text(res.rawOutput.isEmpty ? "(Empty output)" : res.rawOutput)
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
                }
            }
            .padding(12)
        }
    }

    func applyDBEngineDefaults(_ engine: DBEngineKind) {
        dbPortText = "\(engine.defaultPort)"
        switch engine {
        case .postgres:
            if dbUsername.isEmpty || dbUsername == "root" { dbUsername = "postgres" }
            if dbDatabase.isEmpty || dbDatabase == "0" { dbDatabase = "postgres" }
            dbQueryText = "SELECT version();"
        case .mysql:
            if dbUsername.isEmpty || dbUsername == "postgres" { dbUsername = "root" }
            if dbDatabase == "postgres" || dbDatabase == "0" { dbDatabase = "" }
            dbQueryText = "SELECT VERSION();"
        case .redis:
            dbUsername = ""
            dbDatabase = "0"
            dbQueryText = "PING"
        }
    }

    func loadDBPasswordFromKeychain(for engine: DBEngineKind) {
        let key = DevOpsCloudStudioSheet.dbPasswordKeychainKey(for: engine)
        let stored = KeychainVault.loadString(forKey: key) ?? ""
        dbPasswordInput = stored
        dbHasStoredPassword = !stored.isEmpty
    }

    private func saveDBPasswordToKeychain() {
        let key = DevOpsCloudStudioSheet.dbPasswordKeychainKey(for: dbEngine)
        if dbPasswordInput.isEmpty {
            KeychainVault.delete(forKey: key)
            dbHasStoredPassword = false
            actionNotice = L10n.tr("Đã xóa mật khẩu trống khỏi Keychain.", "Cleared empty password from Keychain.")
        } else {
            KeychainVault.saveString(dbPasswordInput, forKey: key)
            dbHasStoredPassword = true
            actionNotice = L10n.tr("Đã lưu mật khẩu \(dbEngine.displayName) vào Keychain.", "Saved {0} password in Keychain.", values: ["\(dbEngine.displayName)"])
        }
    }

    private func clearDBPasswordFromKeychain() {
        let key = DevOpsCloudStudioSheet.dbPasswordKeychainKey(for: dbEngine)
        KeychainVault.delete(forKey: key)
        dbPasswordInput = ""
        dbHasStoredPassword = false
        actionNotice = L10n.tr("Đã xóa mật khẩu \(dbEngine.displayName) khỏi Keychain.", "Deleted {0} password from Keychain.", values: ["\(dbEngine.displayName)"])
    }

    private func currentDBConfig() -> DBConnectionConfig? {
        guard let port = Int(dbPortText.trimmingCharacters(in: .whitespacesAndNewlines)),
              NetCryptoUtilityCore.isValidPort(port) else {
            return nil
        }
        return DBConnectionConfig(
            engine: dbEngine,
            host: dbHost.trimmingCharacters(in: .whitespacesAndNewlines),
            port: port,
            database: dbDatabase.trimmingCharacters(in: .whitespacesAndNewlines),
            username: dbUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private func effectiveDBPassword(for engine: DBEngineKind) -> String? {
        if engine == dbEngine && !dbPasswordInput.isEmpty {
            return dbPasswordInput
        }
        return KeychainVault.loadString(forKey: DevOpsCloudStudioSheet.dbPasswordKeychainKey(for: engine))
    }

    private func runDBListTables() {
        guard sshService.isConnected else {
            errorNotice = L10n.tr("Chưa kết nối SSH tới VPS.", "Not connected to SSH VPS.")
            return
        }
        guard let config = currentDBConfig() else {
            errorNotice = L10n.tr("Cấu hình kết nối DB không hợp lệ.", "Invalid DB connection parameters.")
            return
        }
        let listQuery: String
        switch config.engine {
        case .postgres:
            listQuery = "SELECT table_schema, table_name, table_type FROM information_schema.tables WHERE table_schema NOT IN ('pg_catalog', 'information_schema') ORDER BY table_schema, table_name LIMIT 200;"
        case .mysql:
            listQuery = config.database.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "SHOW DATABASES;"
                : "SHOW FULL TABLES;"
        case .redis:
            listQuery = "SCAN 0 COUNT 100"
        }
        guard let built = MultiDBQueryCore.buildQueryCommandWithStdinPassword(
            config: config,
            query: listQuery,
            password: effectiveDBPassword(for: config.engine)
        ) else {
            errorNotice = L10n.tr("Cấu hình kết nối DB không hợp lệ.", "Invalid DB connection parameters.")
            return
        }
        executeBuiltDBCommand(built.command, stdinSecretLine: built.stdinSecretLine, engine: config.engine)
    }

    private func submitDBQuery() {
        guard sshService.isConnected else {
            errorNotice = L10n.tr("Chưa kết nối SSH tới VPS.", "Not connected to SSH VPS.")
            return
        }
        guard let config = currentDBConfig() else {
            errorNotice = L10n.tr("Cổng hoặc thông tin DB không hợp lệ.", "Invalid DB host or port.")
            return
        }
        let query = dbQueryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard MultiDBQueryCore.buildQueryCommandWithStdinPassword(
            config: config,
            query: query,
            password: effectiveDBPassword(for: config.engine)
        ) != nil else {
            errorNotice = L10n.tr("Truy vấn hoặc cấu hình DB không hợp lệ.", "Invalid DB query or connection parameters.")
            return
        }
        if MultiDBQueryCore.isMutatingQuery(query, engine: config.engine) {
            requestConfirmation(.dbMutatingQuery(config: config, query: query))
        } else {
            executeDBQueryNow(config: config, query: query)
        }
    }

    func executeDBQueryNow(config: DBConnectionConfig, query: String) {
        guard let built = MultiDBQueryCore.buildQueryCommandWithStdinPassword(
            config: config,
            query: query,
            password: effectiveDBPassword(for: config.engine)
        ) else {
            errorNotice = L10n.tr("Không thể tạo lệnh DB an toàn.", "Could not construct safe DB command.")
            return
        }
        executeBuiltDBCommand(built.command, stdinSecretLine: built.stdinSecretLine, engine: config.engine)
    }

    private func executeBuiltDBCommand(
        _ command: String,
        stdinSecretLine: String?,
        engine: DBEngineKind
    ) {
        dbRunID &+= 1
        let runID = dbRunID
        let capturedEpoch = sshService.connectionEpoch
        let capturedRoot = workspace.rootURL.standardizedFileURL
        let stdinData = stdinSecretLine.flatMap { $0.data(using: .utf8) } ?? Data()
        isRunningDB = true
        errorNotice = nil

        Task {
            let result = await sshService.executeCommandOnVPSWithStdin(
                command,
                stdinData: stdinData,
                in: nil,
                timeoutSeconds: 30
            )
            guard runID == dbRunID,
                  capturedEpoch == sshService.connectionEpoch,
                  capturedRoot == workspace.rootURL.standardizedFileURL else {
                return
            }
            isRunningDB = false
            let output = result.output
            if DevOpsCloudStudioSheet.isSSHErrorOutput(output) {
                errorNotice = output
                return
            }
            let parsed = MultiDBQueryCore.parseTabularOutput(output, engine: engine)
            dbResult = parsed
            if result.exitCode != 0 || output.contains("[Process exited with code") {
                errorNotice = output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "[Process exited with code \(result.exitCode)]"
                    : output
            } else {
                actionNotice = L10n.tr(
                    "Hoàn tất \(engine.displayName): \(parsed.rowCount) dòng.",
                    "{0} returned {1} row(s).", values: ["\(engine.displayName)", "\(parsed.rowCount)"])
            }
        }
    }
}
