import Foundation
import SwiftUI
import UniformTypeIdentifiers
import UIKit

public struct SettingsAndThemesSheet: View {
    @ObservedObject var preferences: EditorPreferences
    @ObservedObject var liveServer: LiveServerService
    @ObservedObject var runner: CodeRunnerService
    @ObservedObject var daemonService: LocalDaemonService
    @ObservedObject var aiService: AIAgentService
    @ObservedObject private var watchdog = PerformanceWatchdogService.shared
    @ObservedObject private var cloudAccount = CloudAccountService.shared
    var onOpenCloudHub: () -> Void = {}
    var onOpenDaemonManager: () -> Void = {}
    @Environment(\.dismiss) private var dismiss

    @State private var showThemeStudio: Bool = false
    @State private var copiedBanner: Bool = false
    @State private var copiedTelegram: Bool = false
    @State private var copiedWatchdogReport: Bool = false
    @State private var themeImportMessage: String? = nil
    @State private var showCloudEndpointEditor: Bool = false
    @State private var cloudEndpointDraft: String = ""
    @State private var cloudEndpointFeedback: String? = nil
    @State private var cloudEmailDraft: String = ""
    @State private var cloudOTPDraft: String = ""

    public init(
        preferences: EditorPreferences,
        liveServer: LiveServerService,
        runner: CodeRunnerService,
        daemonService: LocalDaemonService,
        aiService: AIAgentService,
        onOpenCloudHub: @escaping () -> Void = {},
        onOpenDaemonManager: @escaping () -> Void = {}
    ) {
        self.preferences = preferences
        self.liveServer = liveServer
        self.runner = runner
        self.daemonService = daemonService
        self.aiService = aiService
        self.onOpenCloudHub = onOpenCloudHub
        self.onOpenDaemonManager = onOpenDaemonManager
    }

    public var body: some View {
        CompatibleNavigationContainer {
            Form {
                // MARK: - 0. 3012 Developer Brand Identity Header
                Section {
                    HStack(spacing: 14) {
                        IDECodeMarkVector(size: 52)
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .center, spacing: 10) {
                                Brand3012WordmarkView(height: 19, inkColor: .primary)
                                Text("v" + ((Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "9.17.1"))
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color(red: 16 / 255, green: 185 / 255, blue: 129 / 255).opacity(0.16))
                                    .foregroundColor(Color(red: 16 / 255, green: 185 / 255, blue: 129 / 255))
                                    .cornerRadius(4)
                            }
                            Text("Native Code Editor & Remote Workstation")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                // MARK: - 1. Interface Language (Default: Tiếng Việt)
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(AppLanguage.allCases) { lang in
                                let isSelected = (preferences.appLanguage == lang)
                                Button {
                                    preferences.appLanguage = lang
                                } label: {
                                    HStack(spacing: 6) {
                                        Text(lang.shortBadge)
                                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(isSelected ? Color.accentColor : Color.secondary.opacity(0.18))
                                            .foregroundColor(isSelected ? .white : .primary)
                                            .cornerRadius(4)
                                        Text(lang.nativeName)
                                            .font(.system(size: 12, weight: isSelected ? .bold : .medium))
                                            .foregroundColor(.primary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(isSelected ? Color.accentColor.opacity(0.14) : Color(uiColor: .secondarySystemBackground))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8)
                                            .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                                    )
                                    .cornerRadius(8)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    Picker(
                        preferences.tr(
                            "Ngôn ngữ giao diện",
                            "Interface Language",
                            zh: "界面语言",
                            ja: "表示言語",
                            ko: "인터페이스 언어",
                            ru: "Язык интерфейса",
                            es: "Idioma de la interfaz"
                        ),
                        selection: $preferences.appLanguage
                    ) {
                        ForEach(AppLanguage.allCases) { lang in
                            Text("\(lang.shortBadge) — \(lang.displayName(in: preferences.appLanguage))").tag(lang)
                        }
                    }

                    if preferences.appLanguage != .vietnamese {
                        Button {
                            preferences.appLanguage = .vietnamese
                        } label: {
                            Label(
                                preferences.tr(
                                    "Đặt lại Tiếng Việt (Mặc định)",
                                    "Reset to Tiếng Việt (Default)",
                                    zh: "恢复默认语言 (Tiếng Việt)",
                                    ja: "Tiếng Việt（デフォルト）に戻す",
                                    ko: "Tiếng Việt(기본값)으로 복원",
                                    ru: "Сбросить на Tiếng Việt (По умолчанию)",
                                    es: "Restablecer a Tiếng Việt (Predeterminado)"
                                ),
                                systemImage: "arrow.uturn.backward.circle"
                            )
                            .font(.body.weight(.semibold))
                        }
                    }
                } header: {
                    Text(preferences.tr(
                        "Ngôn Ngữ Giao Diện (Mặc định: Tiếng Việt)",
                        "Interface Language (Default: Vietnamese)",
                        zh: "界面语言（默认：越南语）",
                        ja: "表示言語（デフォルト：ベトナム語）",
                        ko: "인터페이스 언어 (기본값: 베트남어)",
                        ru: "Язык интерфейса (По умолчанию: Вьетнамский)",
                        es: "Idioma de la Interfaz (Predeterminado: Vietnamita)"
                    ))
                }

                // MARK: - 1b. Quick Privacy & Background AI Controls
                Section {
                    SettingsPrivacyBlurToggleRow(
                        title: preferences.tr(
                            "Làm mờ code khi thoát app (Privacy Blur)",
                            "Blur Code When Leaving App (Privacy Blur)",
                            zh: "离开应用时模糊代码 (Privacy Blur)",
                            ja: "アプリ切替時にコードをぼかす (Privacy Blur)",
                            ko: "앱 전환 시 코드 흐리게 (Privacy Blur)",
                            ru: "Размывать код при выходе (Privacy Blur)",
                            es: "Desenfocar código al salir (Privacy Blur)"
                        ),
                        caption: preferences.tr(
                            "Ẩn mã nguồn trong màn hình đa nhiệm iOS",
                            "Hide source code in the iOS App Switcher",
                            zh: "在 iOS 多任务切换界面隐藏源代码",
                            ja: "iOS アプリスイッチャーでソースコードを隠す",
                            ko: "iOS 앱 전환기에서 소스 코드 숨기기",
                            ru: "Скрывает исходный код в переключателе приложений iOS",
                            es: "Oculta el código fuente en el selector de apps de iOS"
                        )
                    )

                    SettingsBackgroundAIToggleRow(
                        title: preferences.tr(
                            "Cho phép AI chạy ngầm khi chuyển app",
                            "Allow AI to Run in Background When Switching Apps",
                            zh: "切换应用时允许 AI 后台运行",
                            ja: "アプリ切替時に AI のバックグラウンド実行を許可",
                            ko: "앱 전환 시 AI 백그라운드 실행 허용",
                            ru: "Разрешить фоновую работу ИИ при смене приложения",
                            es: "Permitir que la IA siga en segundo plano al cambiar de app"
                        ),
                        caption: preferences.tr(
                            "Giữ tác vụ AI tiếp tục khi rời 3012; tự tắt âm nền và gửi thông báo khi hoàn tất.",
                            "Keeps AI turns alive when leaving 3012; auto-releases background audio and notifies when done.",
                            zh: "离开 3012 时保持 AI 任务运行；完成后自动释放音频并通知。",
                            ja: "3012 を離れても AI 処理を継続し、完了時に自動解放して通知します。",
                            ko: "3012를 벗어나도 AI 작업을 유지하며 완료 시 자동으로 오디오를 해제하고 알립니다.",
                            ru: "Сохраняет работу ИИ при выходе из 3012, освобождает аудио и отправляет уведомление.",
                            es: "Mantiene la IA activa al salir de 3012; libera el audio y notifica al terminar."
                        )
                    )
                } header: {
                    Text(preferences.tr(
                        "Quyền Riêng Tư & Chạy Ngầm AI",
                        "Privacy & Background AI",
                        zh: "隐私与后台 AI",
                        ja: "プライバシーとバックグラウンド AI",
                        ko: "개인정보 보호 및 백그라운드 AI",
                        ru: "Конфиденциальность и фоновый ИИ",
                        es: "Privacidad e IA en Segundo Plano"
                    ))
                }

                // MARK: - 1c. 3012 Cloud Account, Subscription Quota & AI Gateway
                cloudAccountSection

                // MARK: - 1d. 3012 Cloud Remote Catalog & App Updates
                Section {
                    let currentVer = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "9.17.1"
                    let currentBuild = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "60"
                    let sourceText = aiService.cloudBootstrapSourceLabel.isEmpty
                        ? preferences.tr("Dự phòng cục bộ", "Built-in Fallback")
                        : aiService.cloudBootstrapSourceLabel
                    let freeModelCount = aiService.freeLLMDirectory.reduce(0) { $0 + $1.models.count }

                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(preferences.tr("Phiên bản đang cài", "Installed Version"))
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("\(sourceText) • \(aiService.freeLLMDirectory.count) providers • \(freeModelCount) models")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Text("v\(currentVer) (\(currentBuild))")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    Button {
                        Task { @MainActor () -> Void in
                            await aiService.refreshFreeLLMDirectory(force: true)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if aiService.isCheckingCloudBootstrap || aiService.isRefreshingFreeLLMDirectory {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "arrow.clockwise.icloud")
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            Text(preferences.tr(
                                "Kiểm tra cập nhật & Đồng bộ AI Free",
                                "Check for Updates & Sync Free AI"
                            ))
                            .font(.system(size: 14, weight: .semibold))
                        }
                    }
                    .disabled(aiService.isCheckingCloudBootstrap || aiService.isRefreshingFreeLLMDirectory)

                    if let update = aiService.cloudAppUpdate {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label(
                                    preferences.tr(
                                        "Có bản mới v\(update.version) (Build \(update.buildNumber))",
                                        "New Version v\(update.version) (Build \(update.buildNumber))"
                                    ),
                                    systemImage: "arrow.down.circle.fill"
                                )
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(Color(red: 16 / 255, green: 185 / 255, blue: 129 / 255))
                                Spacer()
                            }
                            let changelog = update.localizedChangelog(isVietnamese: preferences.appLanguage == .vietnamese)
                            if !changelog.isEmpty {
                                Text(changelog)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            if let url = update.primaryActionURL {
                                Button {
                                    guard !BiometricVaultService.shared.isLocked else { return }
                                    UIApplication.shared.open(url)
                                } label: {
                                    Label(
                                        preferences.tr("Tải 3012-Unsigned.ipa mới", "Download New Release"),
                                        systemImage: "arrow.down.to.line"
                                    )
                                    .font(.system(size: 13, weight: .semibold))
                                }
                                .buttonStyle(.borderless)
                                .padding(.top, 2)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    if let statusMsg = aiService.cloudBootstrapStatusMessage, !statusMsg.isEmpty {
                        Text(statusMsg)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    DisclosureGroup(
                        preferences.tr("Máy chủ 3012 Cloud (Tùy chọn)", "3012 Cloud Endpoint (Optional)"),
                        isExpanded: $showCloudEndpointEditor
                    ) {
                        VStack(alignment: .leading, spacing: 8) {
                            TextField(CloudBootstrapCore.defaultBaseURL, text: $cloudEndpointDraft)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                                .keyboardType(.URL)
                                .font(.system(size: 12.5, design: .monospaced))
                                .onAppear {
                                    if cloudEndpointDraft.isEmpty {
                                        cloudEndpointDraft = aiService.cloudBootstrapBaseURL
                                    }
                                }

                            HStack(spacing: 12) {
                                Button(preferences.tr("Lưu URL", "Save URL")) {
                                    if aiService.updateCloudBootstrapBaseURL(cloudEndpointDraft) {
                                        cloudEndpointDraft = aiService.cloudBootstrapBaseURL
                                        cloudEndpointFeedback = preferences.tr(
                                            "Đã lưu máy chủ: \(aiService.cloudBootstrapBaseURL)",
                                            "Saved endpoint: \(aiService.cloudBootstrapBaseURL)"
                                        )
                                    } else {
                                        cloudEndpointFeedback = preferences.tr(
                                            "URL không hợp lệ — chỉ chấp nhận HTTPS công khai.",
                                            "Invalid URL — public HTTPS origin required."
                                        )
                                    }
                                }
                                .font(.system(size: 13, weight: .semibold))
                                .buttonStyle(.borderless)

                                Button(preferences.tr("Mặc định", "Reset")) {
                                    _ = aiService.updateCloudBootstrapBaseURL("")
                                    cloudEndpointDraft = aiService.cloudBootstrapBaseURL
                                    cloudEndpointFeedback = preferences.tr(
                                        "Đã khôi phục mặc định (\(CloudBootstrapCore.defaultBaseURL)).",
                                        "Restored default (\(CloudBootstrapCore.defaultBaseURL))."
                                    )
                                }
                                .font(.system(size: 13))
                                .foregroundColor(.secondary)
                                .buttonStyle(.borderless)
                            }

                            if let fb = cloudEndpointFeedback {
                                Text(fb)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.top, 4)
                    }
                } header: {
                    Text(preferences.tr(
                        "3012 Cloud & Cập Nhật Ứng Dụng",
                        "3012 Cloud & App Updates"
                    ))
                }

                // MARK: - 2. Author & Developer Info
                Section {
                    authorInfoRow(
                        label: preferences.tr("Tác giả", "Author", zh: "作者", ja: "作者", ko: "작성자", ru: "Автор", es: "Autor"),
                        value: IDEAuthorInfo.fullName
                    )
                    authorInfoRow(
                        label: "Telegram",
                        value: IDEAuthorInfo.telegramHandle,
                        monospaced: true
                    )
                    authorInfoRow(
                        label: preferences.tr("Giấy phép", "License", zh: "许可证", ja: "ライセンス", ko: "라이선스", ru: "Лицензия", es: "Licencia"),
                        value: "\(IDEAuthorInfo.licenseName) (Open Source)"
                    )

                    Button {
                        guard !BiometricVaultService.shared.isLocked else { return }
                        UIApplication.shared.open(IDEAuthorInfo.telegramURL)
                    } label: {
                        Label(
                            preferences.tr(
                                "Liên hệ qua Telegram (\(IDEAuthorInfo.telegramHandle))",
                                "Contact via Telegram (\(IDEAuthorInfo.telegramHandle))",
                                zh: "通过 Telegram 联系 (\(IDEAuthorInfo.telegramHandle))",
                                ja: "Telegram で連絡 (\(IDEAuthorInfo.telegramHandle))",
                                ko: "Telegram으로 연락 (\(IDEAuthorInfo.telegramHandle))",
                                ru: "Связаться в Telegram (\(IDEAuthorInfo.telegramHandle))",
                                es: "Contactar por Telegram (\(IDEAuthorInfo.telegramHandle))"
                            ),
                            systemImage: "paperplane.fill"
                        )
                        .font(.body.weight(.semibold))
                    }

                    Button {
                        UIPasteboard.general.string = IDEAuthorInfo.telegramHandle
                        copiedTelegram = true
                    } label: {
                        Label(
                            copiedTelegram
                                ? preferences.tr("Đã sao chép \(IDEAuthorInfo.telegramHandle)!", "Copied \(IDEAuthorInfo.telegramHandle)!", zh: "已复制 \(IDEAuthorInfo.telegramHandle)！", ja: "\(IDEAuthorInfo.telegramHandle) をコピーしました！", ko: "\(IDEAuthorInfo.telegramHandle) 복사됨!", ru: "Скопировано: \(IDEAuthorInfo.telegramHandle)!", es: "¡Copiado \(IDEAuthorInfo.telegramHandle)!")
                                : preferences.tr("Sao chép Telegram (\(IDEAuthorInfo.telegramHandle))", "Copy Telegram Handle (\(IDEAuthorInfo.telegramHandle))", zh: "复制 Telegram (\(IDEAuthorInfo.telegramHandle))", ja: "Telegram ID をコピー (\(IDEAuthorInfo.telegramHandle))", ko: "Telegram 아이디 복사 (\(IDEAuthorInfo.telegramHandle))", ru: "Копировать Telegram (\(IDEAuthorInfo.telegramHandle))", es: "Copiar Telegram (\(IDEAuthorInfo.telegramHandle))"),
                            systemImage: copiedTelegram ? "checkmark.circle.fill" : "doc.on.doc"
                        )
                    }

                    Button {
                        guard !BiometricVaultService.shared.isLocked else { return }
                        UIApplication.shared.open(IDEAuthorInfo.githubRepoURL)
                    } label: {
                        Label(
                            preferences.tr(
                                "Mã nguồn GitHub (userlethekhoi/3012)",
                                "GitHub Repository (userlethekhoi/3012)",
                                zh: "GitHub 开源仓库 (userlethekhoi/3012)",
                                ja: "GitHub リポジトリ (userlethekhoi/3012)",
                                ko: "GitHub 저장소 (userlethekhoi/3012)",
                                ru: "Репозиторий GitHub (userlethekhoi/3012)",
                                es: "Repositorio GitHub (userlethekhoi/3012)"
                            ),
                            systemImage: "chevron.left.forwardslash.chevron.right"
                        )
                    }
                } header: {
                    Text(preferences.tr(
                        "Thông Tin Tác Giả & Nhà Phát Triển",
                        "Author & Developer",
                        zh: "作者与开发者信息",
                        ja: "作者・開発者情報",
                        ko: "작성자 및 개발자 정보",
                        ru: "Автор и разработчик",
                        es: "Autor y Desarrollador"
                    ))
                }

                // MARK: - 3. Code Intelligence, Auto-Format & Inline Diagnostics Toggles
                Section {
                    Toggle(preferences.tr("Bật gợi ý code thông minh như VS Code (IntelliSense)", "Enable VS Code Smart IntelliSense", zh: "启用智能代码补全 (IntelliSense)", ja: "スマートコード補完を有効化 (IntelliSense)", ko: "스마트 코드 완성 활성화 (IntelliSense)", ru: "Умное автодополнение (IntelliSense)", es: "Autocompletado inteligente (IntelliSense)"), isOn: $preferences.enableCodeCompletion)
                    Toggle(preferences.tr("Gợi ý code mờ (Inline Ghost Text • Tab)", "Inline Ghost Text Suggestions (Tab)", zh: "内联灰色代码提示 (Inline Ghost Text • Tab)", ja: "インラインゴースト補完 (Inline Ghost Text • Tab)", ko: "인라인 고스트 코드 제안 (Inline Ghost Text • Tab)", ru: "Встроенные подсказки (Inline Ghost Text • Tab)", es: "Sugerencias fantasma en línea (Inline Ghost Text • Tab)"), isOn: $preferences.enableInlineGhostText)
                    Toggle(preferences.tr("Bật tô sáng & báo lỗi trực tiếp (Inline Diagnostics)", "Enable Inline Error Diagnostics", zh: "启用实时内联错误诊断", ja: "インラインエラー診断を有効化", ko: "인라인 오류 진단 활성화", ru: "Встроенная диагностика ошибок", es: "Diagnóstico de errores en línea"), isOn: $preferences.enableLiveDiagnostics)
                    Toggle(preferences.tr("Tự động Format Code theo ngôn ngữ khi Lưu / Chạy", "Auto-Format Code on Save / Run", zh: "保存/运行时自动格式化代码", ja: "保存・実行時に自動フォーマット", ko: "저장/실행 시 자동 코드 포맷", ru: "Автоформатирование при сохранении/запуске", es: "Formateo automático al guardar / ejecutar"), isOn: $preferences.formatOnSave)
                    Toggle(preferences.tr("Tự động thụt lề thông minh khi nhấn Enter", "Smart Auto-Indent on Return", zh: "回车时智能自动缩进", ja: "改行時にスマートインデント", ko: "Enter 시 스마트 자동 들여쓰기", ru: "Умный автоотступ по Enter", es: "Sangría automática inteligente al pulsar Enter"), isOn: $preferences.autoIndentOnReturn)
                    Toggle(preferences.tr("Tự động lưu & ghi lịch sử phiên bản (Auto-Save)", "Auto-Save & Record Version Snapshots", zh: "自动保存并记录版本历史", ja: "自動保存とバージョン履歴を記録", ko: "자동 저장 및 버전 기록", ru: "Автосохранение и история версий", es: "Autoguardado e historial de versiones"), isOn: $preferences.enableAutoSave)
                    Toggle(preferences.tr("Hiện thanh đường dẫn & danh sách hàm (Breadcrumbs)", "Show Breadcrumbs & Symbol Outline", zh: "显示面包屑导航与符号列表", ja: "パンくずリストとシンボル一覧を表示", ko: "경로 탐색 및 심볼 아웃라인 표시", ru: "Показывать навигацию (Breadcrumbs)", es: "Mostrar ruta de navegación (Breadcrumbs)"), isOn: $preferences.showBreadcrumbs)
                    Toggle(preferences.tr("Cho phép gập/mở khối code (Code Folding)", "Enable Code Folding", zh: "允许代码折叠", ja: "コード折りたたみを有効化", ko: "코드 접기 활성화", ru: "Сворачивание блоков кода", es: "Plegado de código"), isOn: $preferences.enableCodeFolding)
                } header: {
                    Text(preferences.tr(
                        "Gợi Ý Code Thông Minh, Format & Báo Lỗi Trực Tiếp",
                        "Smart IntelliSense, Formatting & Diagnostics",
                        zh: "智能代码提示、格式化与错误诊断",
                        ja: "スマート補完・フォーマット・エラー診断",
                        ko: "스마트 자동완성, 포맷 및 오류 진단",
                        ru: "IntelliSense, форматирование и диагностика",
                        es: "IntelliSense, Formato y Diagnóstico"
                    ))
                } footer: {
                    Text(preferences.tr(
                        "Hỗ trợ nhận diện 64 ngôn ngữ lập trình, gợi ý Fuzzy/CamelCase, gợi ý thành phần sau dấu chấm (./::/->), gõ tắt Emmet HTML và tự động căn chỉnh định dạng code chuẩn theo từng ngôn ngữ.",
                        "Supports 64 programming languages, Fuzzy/CamelCase ranking, member triggers (./::/->), Emmet HTML expansion, and language-aware formatting."
                    ))
                }

                // MARK: - 4. Full Syntax Color & App Theme Gallery + Theme Studio
                Section(preferences.tr(
                    "Bộ Sưu Tập Theme Màu Code & Giao Diện App",
                    "Syntax Themes & App Appearance",
                    zh: "代码配色主题与外观",
                    ja: "シンタックステーマ＆外観",
                    ko: "코드 테마 및 앱 외관",
                    ru: "Темы подсветки и интерфейс",
                    es: "Temas de Sintaxis y Apariencia"
                )) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(preferences.allThemes) { theme in
                                themePreviewCard(theme)
                            }
                        }
                        .padding(.vertical, 6)
                    }

                    Picker(preferences.tr("Chọn nhanh Theme", "Quick Theme Picker", zh: "快速选择主题", ja: "テーマを選択", ko: "빠른 테마 선택", ru: "Выбор темы", es: "Selección rápida de tema"), selection: $preferences.selectedThemeID) {
                        ForEach(preferences.allThemes) { theme in
                            Text(theme.name).tag(theme.id)
                        }
                    }

                    // App Accent Swatch Bar
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(preferences.tr("Màu nhấn ứng dụng (App Accent)", "App Accent Color", zh: "应用强调色", ja: "アクセントカラー", ko: "앱 강조 색상", ru: "Акцентный цвет", es: "Color de acento"))
                                .font(.subheadline)
                            Spacer()
                            Text(preferences.customAccentHex.isEmpty ? preferences.tr("Theo Theme", "From Theme") : preferences.customAccentHex)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundColor(.secondary)
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(EditorPreferences.appAccentPresets, id: \.name) { preset in
                                    let isSelected = (preferences.customAccentHex == preset.hex)
                                    Button {
                                        preferences.customAccentHex = preset.hex
                                    } label: {
                                        HStack(spacing: 5) {
                                            Circle()
                                                .fill(preset.hex.isEmpty ? Color(hex: preferences.activePalette.accent) : Color(hex: preset.hex))
                                                .frame(width: 14, height: 14)
                                            Text(preset.hex.isEmpty ? preferences.tr("Theo Theme", "From Theme") : preset.name)
                                                .font(.system(size: 11.5, weight: isSelected ? .bold : .regular))
                                        }
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 5)
                                        .background(isSelected ? Color.accentColor.opacity(0.18) : Color(uiColor: .secondarySystemBackground))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8)
                                                .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                                        )
                                        .cornerRadius(8)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)

                    Button {
                        showThemeStudio = true
                    } label: {
                        Label(preferences.tr("Mở Theme Studio (Tự chỉnh màu Code & Nền App)", "Open Theme Studio (Customize Code & App Colors)", zh: "打开 Theme Studio（自定义配色）", ja: "Theme Studio を開く（カスタム配色）", ko: "Theme Studio 열기 (색상 맞춤 설정)", ru: "Открыть Theme Studio (Настройка цветов)", es: "Abrir Theme Studio (Personalizar colores)"), systemImage: "paintpalette")
                            .font(.body.weight(.semibold))
                    }

                    Button {
                        NativeDocumentPickerPresenter.shared.presentPicker(mode: .themeJSON) { pickedURL in
                            defer { try? FileManager.default.removeItem(at: pickedURL) }
                            let maxThemeBytes = 5 * 1024 * 1024
                            if let fileSize = (try? pickedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize)
                                ?? ((try? FileManager.default.attributesOfItem(atPath: pickedURL.path)[.size] as? NSNumber)?.intValue),
                               fileSize > maxThemeBytes {
                                themeImportMessage = preferences.tr(
                                    "File theme .json vượt quá giới hạn 5 MB.",
                                    "Selected theme .json exceeds the 5 MB limit."
                                )
                                return
                            }
                            let fallbackName = pickedURL.deletingPathExtension().lastPathComponent
                            guard let raw = try? Data(contentsOf: pickedURL) else {
                                themeImportMessage = preferences.tr(
                                    "Không đọc được file theme .json đã chọn.",
                                    "Could not read the selected theme .json file."
                                )
                                return
                            }
                            guard raw.count <= maxThemeBytes else {
                                themeImportMessage = preferences.tr(
                                    "File theme .json vượt quá giới hạn 5 MB.",
                                    "Selected theme .json exceeds the 5 MB limit."
                                )
                                return
                            }
                            let cleaned = ExtensionStoreService.stripJSONComments(from: raw) ?? raw
                            if let imported = VSCodeThemeImporter.parse(jsonData: cleaned, fallbackName: fallbackName) {
                                preferences.upsertCustomTheme(imported)
                                themeImportMessage = preferences.tr(
                                    "[OK] Đã nhập & áp dụng theme \"\(imported.name)\".",
                                    "[OK] Imported & applied theme \"\(imported.name)\"."
                                )
                            } else {
                                themeImportMessage = preferences.tr(
                                    "File .json không đúng cấu trúc VS Code Color Theme.",
                                    "Selected .json is not a valid VS Code Color Theme."
                                )
                            }
                        }
                    } label: {
                        Label(preferences.tr("Import File Theme .json từ VS Code", "Import VS Code Theme .json", zh: "导入 VS Code .json 主题", ja: "VS Code .json テーマを読み込む", ko: "VS Code 테마 .json 가져오기", ru: "Импорт темы .json из VS Code", es: "Importar tema .json de VS Code"), systemImage: "square.and.arrow.down")
                    }

                    if let msg = themeImportMessage {
                        Text(msg)
                            .font(.footnote)
                            .foregroundColor(msg.hasPrefix("[OK]") ? .green : .red)
                    }
                }

                // MARK: - 5. Font & Editor Layout
                Section(preferences.tr(
                    "Font Chữ & Hiển Thị Vùng Code",
                    "Typography & Editor Layout",
                    zh: "字体与编辑器布局",
                    ja: "フォントとエディタ表示",
                    ko: "글꼴 및 에디터 레이아웃",
                    ru: "Шрифты и отображение редактора",
                    es: "Fuente y Diseño del Editor"
                )) {
                    Picker(preferences.tr("Font chữ", "Font Family", zh: "字体", ja: "フォント", ko: "글꼴", ru: "Шрифт", es: "Fuente"), selection: $preferences.fontName) {
                        ForEach(EditorPreferences.availableFonts, id: \.self) { f in
                            Text(f).tag(f)
                        }
                    }

                    VStack(alignment: .leading) {
                        HStack {
                            Text(preferences.tr("Cỡ chữ (Hỗ trợ Pinch-to-Zoom)", "Font Size (Pinch-to-Zoom)", zh: "字号（支持双指缩放）", ja: "文字サイズ（ピンチズーム対応）", ko: "글자 크기 (핀치 줌 지원)", ru: "Размер шрифта (Pinch-to-Zoom)", es: "Tamaño de fuente (Pinch-to-Zoom)"))
                            Spacer()
                            Text("\(Int(preferences.fontSize)) pt")
                                .font(.system(.body, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                        Slider(value: $preferences.fontSize, in: 10...28, step: 0.5)
                    }

                    VStack(alignment: .leading) {
                        HStack {
                            Text(preferences.tr("Giãn dòng (Line Height)", "Line Height", zh: "行高", ja: "行の高さ", ko: "줄 간격", ru: "Межстрочный интервал", es: "Altura de línea"))
                            Spacer()
                            Text(String(format: "%.2fx", preferences.lineHeightMultiplier))
                                .font(.system(.body, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                        Slider(value: $preferences.lineHeightMultiplier, in: 1.0...1.65, step: 0.05)
                    }

                    Picker(preferences.tr("Độ rộng phím Tab", "Tab Width", zh: "Tab 宽度", ja: "タブ幅", ko: "탭 너비", ru: "Ширина Tab", es: "Ancho de tabulación"), selection: $preferences.tabWidth) {
                        Text("2 Spaces").tag(2)
                        Text("4 Spaces").tag(4)
                    }

                    Toggle(preferences.tr("Tự xuống dòng (Word Wrap)", "Word Wrap", zh: "自动换行", ja: "行の折り返し", ko: "자동 줄바꿈", ru: "Перенос строк", es: "Ajuste de línea"), isOn: $preferences.wordWrap)
                    Toggle(preferences.tr("Hiện số dòng (Line Numbers)", "Show Line Numbers", zh: "显示行号", ja: "行番号を表示", ko: "줄 번호 표시", ru: "Номера строк", es: "Mostrar números de línea"), isOn: $preferences.showLineNumbers)
                    Toggle(preferences.tr("Hiện ký tự khoảng trắng ẩn", "Show Invisible Characters", zh: "显示不可见字符", ja: "不可視文字を表示", ko: "공백 문자 표시", ru: "Невидимые символы", es: "Caracteres invisibles"), isOn: $preferences.showInvisibleCharacters)
                }

                // MARK: - 6. Live Server & Safari
                Section(preferences.tr("Live Server (:5500) & Xem Trên Safari", "Live Server (:5500) & Safari Preview", zh: "Live Server (:5500) 与 Safari 预览", ja: "Live Server (:5500) と Safari プレビュー", ko: "Live Server (:5500) 및 Safari 미리보기", ru: "Live Server (:5500) и Safari", es: "Live Server (:5500) y Safari")) {
                    Toggle(preferences.tr("Giữ localhost:5500 chạy ngầm khi mở Safari", "Keep localhost:5500 Alive in Background", zh: "切换至 Safari 时在后台保持 localhost:5500 运行", ja: "Safari 使用中も localhost:5500 をバックグラウンド維持", ko: "Safari 사용 중에도 localhost:5500 백그라운드 유지", ru: "Держать localhost:5500 в фоне для Safari", es: "Mantener localhost:5500 en segundo plano"), isOn: $preferences.keepServerInBackground)
                        .onChange(of: preferences.keepServerInBackground) { enabled in
                            liveServer.updateBackgroundKeepAlive(enabled: enabled)
                            if !enabled {
                                AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(false)
                            }
                        }

                    Text(preferences.tr(
                        "Khi bật tùy chọn này, bạn có thể viết HTML/CSS/JS trong 3012 rồi chuyển sang Safari mở http://localhost:\(liveServer.port) mà iOS không đóng băng máy chủ.",
                        "When enabled, you can edit HTML/CSS/JS in 3012 and switch to Safari at http://localhost:\(liveServer.port) without iOS suspending the server."
                    ))
                    .font(.footnote)
                    .foregroundColor(.secondary)
                }

                // MARK: - 6b. On-Device Local JS Jobs & Optional Keep-Alive
                Section(preferences.tr(
                    "Tiến trình JS Cục bộ & Bot (Trên Máy)",
                    "On-Device JS Jobs & Bot Runner",
                    zh: "本机 JS 任务与 Bot 运行器",
                    ja: "端末内 JS ジョブ・Bot 実行",
                    ko: "기기 내 JS 작업 & 봇 실행",
                    ru: "Локальные JS-задачи и боты",
                    es: "Tareas JS y Bots en el Dispositivo"
                )) {
                    Toggle(
                        preferences.tr(
                            "Giữ kết nối nền nỗ lực tối đa (Best-effort Audio Keep-Alive)",
                            "Best-Effort Background Keep-Alive (iOS-Managed)"
                        ),
                        isOn: $daemonService.keepTerminalAliveInBackground
                    )

                    Toggle(
                        preferences.tr(
                            "Tự khởi động lại Bot nếu gặp lỗi / rớt mạng",
                            "Auto-Restart Bot on Error / Network Drop"
                        ),
                        isOn: $daemonService.autoRestartOnError
                    )

                    Toggle(
                        preferences.tr(
                            "Giữ màn hình luôn sáng khi đang mở 3012",
                            "Prevent Screen Auto-Lock While 3012 is Open"
                        ),
                        isOn: $daemonService.preventScreenSleep
                    )

                    Button {
                        onOpenDaemonManager()
                    } label: {
                        HStack {
                            Label(
                                preferences.tr("Quản lý Bot Telegram & Tiến trình Cục bộ", "Manage Telegram Bots & Local Jobs"),
                                systemImage: "terminal.fill"
                            )
                            Spacer()
                            Text("\(daemonService.runningJobsCount)")
                                .font(.caption.monospacedDigit().weight(.bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(daemonService.runningJobsCount > 0 ? Color.green.opacity(0.2) : Color.secondary.opacity(0.15))
                                .foregroundColor(daemonService.runningJobsCount > 0 ? .green : .secondary)
                                .clipShape(Capsule())
                        }
                    }

                    Text(preferences.tr(
                        "Chạy cục bộ bằng QuickJS trên iPhone/iPad (không dùng VPS chung). Lưu ý: iOS có thể tạm dừng ứng dụng nền tùy mức pin và bộ nhớ; hãy triển khai lên VPS SSH nếu cần chạy liên tục dài hạn.",
                        "Runs locally via QuickJS on your iPhone/iPad (no shared VPS). Note: iOS may suspend background apps under memory or battery pressure; use an SSH VPS for uninterrupted hosting."
                    ))
                    .font(.footnote)
                    .foregroundColor(.secondary)
                }

                // MARK: - 7. Zero-Config Compiler & VPS
                Section(preferences.tr("Zero-Config Compiler & Kết nối VPS Riêng", "Zero-Config Compiler & Private VPS Runner", zh: "零配置编译器与私有 VPS 连接", ja: "ゼロ設定コンパイラと VPS 接続", ko: "제로 설정 컴파일러 및 개인 VPS 연결", ru: "Компилятор Zero-Config и свой VPS", es: "Compilador Zero-Config y VPS Privado")) {
                    TextField(preferences.tr("URL Runner trên VPS (Tùy chọn)", "VPS Runner URL (Optional)", zh: "VPS Runner 地址（可选）", ja: "VPS Runner URL（任意）", ko: "VPS Runner URL (선택)", ru: "URL раннера на VPS (необязательно)", es: "URL del Runner en VPS (Opcional)"), text: $runner.vpsEndpointURL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    SecureField(preferences.tr("VPS Bearer Token (Tùy chọn)", "VPS Bearer Token (Optional)"), text: $runner.vpsAuthToken)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    Button {
                        UIPasteboard.general.string = CodeRunnerService.vpsBootstrapCommand
                        copiedBanner = true
                    } label: {
                        Label(
                            copiedBanner
                                ? preferences.tr("Đã copy lệnh cài Toolchain VPS!", "Copied VPS Toolchain Setup Command!")
                                : preferences.tr("Copy lệnh 1-Click cài C++/Python/Node cho VPS", "Copy 1-Click C++/Python/Node VPS Setup Command"),
                            systemImage: copiedBanner ? "checkmark.circle.fill" : "doc.on.doc"
                        )
                    }

                    Text(preferences.tr(
                        "Mặc định nếu để trống VPS, 3012 vẫn tự biên dịch & chạy ngay C, C++20, Objective-C, Python, Swift, JS bằng Zero-Config Sandbox mà không cần cài MinGW hay sửa PATH.",
                        "Without a VPS configured, 3012 compiles and runs C, C++20, Objective-C, Python, Swift, and JS immediately via Zero-Config Sandbox."
                    ))
                    .font(.footnote)
                    .foregroundColor(.secondary)
                }

                // MARK: - 7b. Local Performance & Crash Diagnostics (Zero-Telemetry)
                performanceWatchdogSection

                // MARK: - 8. Hardware Keyboard Shortcuts Reference
                Section(preferences.tr("Phím Tắt Bàn Phím Bluetooth / Magic Keyboard", "Hardware Keyboard Shortcuts", zh: "外接键盘快捷键", ja: "ハードウェアキーボードショートカット", ko: "외장 키보드 단축키", ru: "Сочетания клавиш (Magic Keyboard)", es: "Atajos de Teclado Físico")) {
                    shortcutRow("Cmd + S", preferences.tr("Lưu file & tự động Format (nếu bật)", "Save & Auto-Format (if enabled)"))
                    shortcutRow("Cmd + Shift + F", preferences.tr("Format Code theo ngôn ngữ hiện tại", "Format Document by Language"))
                    shortcutRow("Cmd + R", preferences.tr("Chạy file hiện tại (Smart Run 30+ ngôn ngữ)", "Smart Run Active File (30+ Languages)"))
                    shortcutRow("Cmd + P", preferences.tr("Mở Command Palette & tìm nhanh file", "Open Command Palette & Quick Open"))
                    shortcutRow("Cmd + /", preferences.tr("Bật/tắt chú thích dòng (Toggle Comment)", "Toggle Line Comment"))
                    shortcutRow("Cmd + B", preferences.tr("Đóng/mở thanh Explorer bên trái", "Toggle Left Explorer Sidebar"))
                    shortcutRow("Cmd + I", preferences.tr("Đóng/mở khung AI Agent Chat", "Toggle AI Agent Chat"))
                    shortcutRow("Cmd + J", preferences.tr("Đóng/mở bảng Terminal / Problems / Web F12", "Toggle Terminal / Problems / Web F12"))
                }
            }
            .studioTapToDismissKeyboard()
            .navigationTitle(preferences.tr(
                "Cài đặt 3012 IDE",
                "3012 IDE Settings",
                zh: "3012 IDE 设置",
                ja: "3012 IDE 設定",
                ko: "3012 IDE 설정",
                ru: "Настройки 3012 IDE",
                es: "Ajustes de 3012 IDE"
            ))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done", zh: "关闭", ja: "閉じる", ko: "닫기", ru: "Готово", es: "Cerrar")) { dismiss() }
                }
            }
            .sheet(isPresented: $showThemeStudio) {
                ThemeStudioEditorSheet(preferences: preferences)
            }
        }
    }

    @ViewBuilder
    private var cloudAccountSection: some View {
        Section {
            Button(action: onOpenCloudHub) {
                Label("3012 Hub", systemImage: "square.and.arrow.up.on.square")
            }
            if cloudAccount.isSignedIn, let user = cloudAccount.user {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 10) {
                        CloudProfileAvatar(address: user.avatarURL)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(user.displayName)
                                    .font(.system(size: 14.5, weight: .semibold))
                                Text(user.planName)
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.16))
                                    .foregroundColor(.accentColor)
                                    .cornerRadius(4)
                            }
                            Text("@\(user.username) • \(user.email)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(cloudAccount.quota?.formattedCreditUSD ?? user.formattedCreditUSD)
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                            if cloudAccount.hasPriorityBuildAccess {
                                Label("Pro Build", systemImage: "bolt.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(.orange)
                            }
                        }
                    }

                    if let q = cloudAccount.quota {
                        VStack(alignment: .leading, spacing: 6) {
                            if q.dailyRequestsLimit > 0 {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(preferences.tr("Lượt AI hôm nay", "Daily AI Requests"))
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                        Spacer()
                                        Text("\(q.dayRequestsUsed) / \(q.dailyRequestsLimit) (\(preferences.tr("còn", "left")) \(q.dayRequestsRemaining))")
                                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    }
                                    ProgressView(value: q.dayRequestUsedFraction)
                                        .tint(q.dayRequestUsedFraction >= 0.85 ? .orange : Color(red: 16 / 255, green: 185 / 255, blue: 129 / 255))
                                }
                            }
                            if q.dailyTokensLimit > 0 {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(preferences.tr("Token trọng số hôm nay", "Daily Weighted Tokens"))
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                        Spacer()
                                        Text("\(CloudAccountCore.formatCompactCount(q.dayTokensUsed)) / \(CloudAccountCore.formatCompactCount(q.dailyTokensLimit))")
                                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    }
                                    ProgressView(value: q.dayTokenUsedFraction)
                                        .tint(q.dayTokenUsedFraction >= 0.85 ? .orange : .accentColor)
                                }
                            }
                            HStack(spacing: 12) {
                                if q.monthlyRequestsLimit > 0 {
                                    Text(preferences.tr(
                                        "Tháng: \(q.monthRequestsUsed)/\(q.monthlyRequestsLimit) lượt",
                                        "Month: \(q.monthRequestsUsed)/\(q.monthlyRequestsLimit) reqs"
                                    ))
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                }
                                Text("\(cloudAccount.gatewayModels.count) models")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                if let src = cloudAccount.lastBillingSource {
                                    Text("• \(src == "plan_quota" ? preferences.tr("Hạn mức gói", "Plan quota") : (src == "credit_wallet" ? preferences.tr("Ví Credit", "Credit") : "Free"))")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(.vertical, 4)

                if aiService.activeProfile?.presetID != CloudAccountCore.cloudPresetID {
                    Button {
                        aiService.activateCloudAccountAIProfile()
                    } label: {
                        Label(
                            preferences.tr("Dùng 3012 Cloud AI làm mặc định", "Use 3012 Cloud AI as Default"),
                            systemImage: "icloud.and.arrow.up"
                        )
                        .font(.system(size: 14, weight: .semibold))
                    }
                }

                Button {
                    Task { @MainActor () -> Void in
                        _ = await cloudAccount.refreshAccountAndQuota(silent: false)
                    }
                } label: {
                    HStack(spacing: 8) {
                        if cloudAccount.isLoading {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                        }
                        Text(preferences.tr("Đồng bộ gói, quota & danh sách model", "Sync Plan, Quota & Models"))
                            .font(.system(size: 13.5, weight: .medium))
                    }
                }
                .disabled(cloudAccount.isLoading)

                if CloudBootstrapCore.defaultDistribution != "appstore",
                   let portalURL = CloudAccountCore.webPortalURL(path: "/dashboard") {
                    Button {
                        guard !BiometricVaultService.shared.isLocked else { return }
                        UIApplication.shared.open(portalURL)
                    } label: {
                        Label(
                            preferences.tr("Mở Cổng Web 3012 Cloud (Nâng gói / Credit)", "Open 3012 Cloud Web Portal"),
                            systemImage: "safari"
                        )
                        .font(.system(size: 13.5, weight: .medium))
                    }
                }

                Button(role: .destructive) {
                    Task { @MainActor () -> Void in
                        await cloudAccount.signOut()
                    }
                } label: {
                    Label(
                        preferences.tr("Đăng xuất 3012 Cloud", "Sign Out of 3012 Cloud"),
                        systemImage: "rectangle.portrait.and.arrow.right"
                    )
                    .font(.system(size: 13.5, weight: .medium))
                }
                .disabled(cloudAccount.isAuthenticating || cloudAccount.isSigningOut)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text(preferences.tr(
                        "Đăng nhập chung tài khoản với 3012.kaydus.xyz để đồng bộ gói cước, quota AI theo gói (9Router / Gateway) và hàng đợi BuildServer Pro ngay trên iPhone.",
                        "Sign in with your 3012.kaydus.xyz account to sync your subscription plan, AI Gateway quotas, and Pro BuildServer priority queue."
                    ))
                    .font(.caption)
                    .foregroundColor(.secondary)

                    if cloudAccount.authProviders.githubOAuth || cloudAccount.authProviders.googleOAuth {
                        HStack(spacing: 10) {
                            if cloudAccount.authProviders.githubOAuth {
                                Button {
                                    Task { @MainActor () -> Void in
                                        _ = await cloudAccount.signInWithOAuth(.github)
                                    }
                                } label: {
                                    Label("GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                                        .font(.system(size: 13, weight: .semibold))
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .disabled(cloudAccount.isAuthenticating)
                            }
                            if cloudAccount.authProviders.googleOAuth {
                                Button {
                                    Task { @MainActor () -> Void in
                                        _ = await cloudAccount.signInWithOAuth(.google)
                                    }
                                } label: {
                                    Label("Google", systemImage: "globe")
                                        .font(.system(size: 13, weight: .semibold))
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .disabled(cloudAccount.isAuthenticating)
                            }
                        }
                    }

                    if cloudAccount.passwordEnabled {
                        CloudPasswordLogin(cloud: cloudAccount)
                    }
                    if let pendingEmail = cloudAccount.otpPendingEmail {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(preferences.tr("Nhập mã OTP 6 số gửi tới \(pendingEmail)", "Enter the 6-digit OTP sent to \(pendingEmail)"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            TextField("123456", text: $cloudOTPDraft)
                                .keyboardType(.numberPad)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                                .padding(8)
                                .background(Color.secondary.opacity(0.10))
                                .cornerRadius(8)

                            HStack(spacing: 10) {
                                Button {
                                    let code = cloudOTPDraft
                                    Task { @MainActor () -> Void in
                                        if await cloudAccount.verifyEmailOTP(email: pendingEmail, code: code) {
                                            cloudOTPDraft = ""
                                            cloudEmailDraft = ""
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        if cloudAccount.isAuthenticating {
                                            ProgressView().controlSize(.small)
                                        }
                                        Text(preferences.tr("Xác nhận & Đăng nhập", "Verify & Sign In"))
                                            .font(.system(size: 13, weight: .semibold))
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(cloudAccount.isAuthenticating || cloudOTPDraft.trimmingCharacters(in: .whitespacesAndNewlines).count < 6)

                                Button(preferences.tr("Đổi email", "Change Email")) {
                                    cloudOTPDraft = ""
                                    cloudAccount.cancelPendingOTP()
                                }
                                .font(.system(size: 13))
                                .foregroundColor(.secondary)
                                .buttonStyle(.borderless)
                            }
                        }
                        .padding(.top, 2)
                    } else if !cloudAccount.authProviders.emailOTP {
                        if !cloudAccount.passwordEnabled {
                        Text(preferences.tr("Đăng nhập bằng email đang tạm ngừng.", "Email sign-in is temporarily unavailable."))
                            .font(.caption).foregroundColor(.secondary)
                        }
                    } else {
                        HStack(spacing: 8) {
                            TextField(
                                preferences.tr("email@domain.com", "email@domain.com"),
                                text: $cloudEmailDraft
                            )
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .font(.system(size: 13.5))
                            .padding(8)
                            .background(Color.secondary.opacity(0.10))
                            .cornerRadius(8)

                            Button {
                                let email = cloudEmailDraft
                                Task { @MainActor () -> Void in
                                    _ = await cloudAccount.requestEmailOTP(email: email)
                                }
                            } label: {
                                if cloudAccount.isAuthenticating {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text(preferences.tr("Gửi OTP", "Send OTP"))
                                        .font(.system(size: 13, weight: .semibold))
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(cloudAccount.isAuthenticating || !cloudEmailDraft.contains("@"))
                        }
                    }
                }
                .padding(.vertical, 4)
                .onAppear {
                    Task { @MainActor () -> Void in
                        await cloudAccount.refreshAuthProviders()
                    }
                }
            }

            if let err = cloudAccount.errorMessage, !err.isEmpty {
                Text(err)
                    .font(.caption)
                    .foregroundColor(.red)
            } else if let status = cloudAccount.statusMessage, !status.isEmpty {
                Text(status)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        } header: {
            Text(preferences.tr("Tài khoản 3012 Cloud (App ↔ Web)", "3012 Cloud Account (App ↔ Web)"))
        }
    }

    @ViewBuilder
    private var performanceWatchdogSection: some View {
        let freezeCount = watchdog.events.filter { $0.kind == .mainThreadFreeze }.count
        let uncleanCount = watchdog.events.filter { $0.kind == .uncleanExit }.count
        let memWarnCount = watchdog.events.filter { $0.kind == .memoryWarning }.count

        Section {
            HStack(spacing: 8) {
                diagnosticCounterBadge(
                    label: "Freeze",
                    count: freezeCount,
                    color: freezeCount > 0 ? .orange : .green
                )
                diagnosticCounterBadge(
                    label: "Crash/OOM",
                    count: uncleanCount,
                    color: uncleanCount > 0 ? .red : .green
                )
                if memWarnCount > 0 {
                    diagnosticCounterBadge(
                        label: "RAM",
                        count: memWarnCount,
                        color: .orange
                    )
                }
                Spacer(minLength: 4)
                Text(String(format: "%.1f MB", watchdog.lastKnownFootprintMB))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 2)

            if watchdog.events.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.shield")
                        .foregroundColor(.green)
                    Text(
                        preferences.tr(
                            "Hoạt động ổn định — chưa ghi nhận treo luồng chính hay thoát bất thường.",
                            "Running smoothly — no main-thread freezes or unclean exits recorded."
                        )
                    )
                    .font(.footnote)
                    .foregroundColor(.secondary)
                }
            } else {
                ForEach(Array(watchdog.events.prefix(5))) { event in
                    watchdogEventRow(event)
                }
                if watchdog.events.count > 5 {
                    Text(
                        preferences.tr(
                            "Hiển thị 5/\(watchdog.events.count) sự kiện gần nhất (báo cáo sao chép gồm đầy đủ).",
                            "Showing latest 5 of \(watchdog.events.count) events (copied report includes all)."
                        )
                    )
                    .font(.caption2)
                    .foregroundColor(.secondary)
                }
            }

            Button {
                UIPasteboard.general.string = watchdog.exportCleanReport()
                copiedWatchdogReport = true
            } label: {
                Label(
                    copiedWatchdogReport
                        ? preferences.tr("Đã sao chép báo cáo sạch!", "Copied Clean Report!")
                        : preferences.tr("Sao chép báo cáo sạch", "Copy Clean Report"),
                    systemImage: copiedWatchdogReport ? "checkmark.circle.fill" : "doc.on.doc"
                )
                .font(.body.weight(.semibold))
            }

            Button(role: .destructive) {
                watchdog.clearDiagnostics()
                copiedWatchdogReport = false
            } label: {
                Label(
                    preferences.tr("Xoá nhật ký", "Clear Diagnostics"),
                    systemImage: "trash"
                )
            }
            .disabled(watchdog.events.isEmpty)
        } header: {
            Text(
                preferences.tr(
                    "Chẩn đoán Hiệu năng & Crash cục bộ (Zero-Telemetry)",
                    "Local Performance & Crash Diagnostics (Zero-Telemetry)"
                )
            )
        } footer: {
            Text(
                preferences.tr(
                    "Giám sát cục bộ 100% trên thiết bị (Zero-Telemetry). Báo cáo xuất ra chỉ gồm số liệu thời gian, màn hình và bộ nhớ — không chứa mật khẩu hay mã nguồn.",
                    "100% local on-device monitoring (zero telemetry). Exported reports contain timing, screen tag, and memory stats only — never secrets or source code."
                )
            )
        }
    }

    @ViewBuilder
    private func diagnosticCounterBadge(label: String, count: Int, color: Color) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10.5, weight: .semibold))
            Text("\(count)")
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule(style: .continuous).fill(color.opacity(0.15)))
        .foregroundColor(color)
    }

    @ViewBuilder
    private func watchdogEventRow(_ event: WatchdogDiagnosticEvent) -> some View {
        let iconName: String = {
            switch event.kind {
            case .mainThreadFreeze: return "exclamationmark.triangle"
            case .uncleanExit: return "exclamationmark.octagon"
            case .memoryWarning: return "memorychip"
            }
        }()
        let tint: Color = {
            switch event.kind {
            case .mainThreadFreeze: return .orange
            case .uncleanExit: return .red
            case .memoryWarning: return .orange
            }
        }()

        HStack(alignment: .top, spacing: 8) {
            Image(systemName: iconName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(tint)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(event.kind.displayTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if event.durationMs > 0 {
                        Text("\(event.durationMs) ms")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundColor(tint)
                    }
                }
                Text(
                    "\(event.timestamp.formatted(date: .abbreviated, time: .shortened)) • \(event.screenTag) • \(String(format: "%.1f MB", event.residentMemoryMB))"
                )
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func authorInfoRow(label: String, value: String, monospaced: Bool = false) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 13.5))
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .font(monospaced ? .system(size: 13.5, weight: .semibold, design: .monospaced) : .system(size: 13.5, weight: .semibold))
                .foregroundColor(.primary)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func themePreviewCard(_ theme: IDEColorPalette) -> some View {
        let isSelected = (preferences.selectedThemeID == theme.id)
        Button {
            preferences.selectedThemeID = theme.id
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Circle().fill(Color(hex: theme.keyword)).frame(width: 8, height: 8)
                    Circle().fill(Color(hex: theme.function)).frame(width: 8, height: 8)
                    Circle().fill(Color(hex: theme.string)).frame(width: 8, height: 8)
                    Circle().fill(Color(hex: theme.number)).frame(width: 8, height: 8)
                    Spacer()
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundColor(Color(hex: theme.accent))
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 0) {
                        Text("fn ")
                            .foregroundColor(Color(hex: theme.keyword))
                        Text("main")
                            .foregroundColor(Color(hex: theme.function))
                        Text("()")
                            .foregroundColor(Color(hex: theme.foreground))
                    }
                    Text("\"3012 IDE\"")
                        .foregroundColor(Color(hex: theme.string))
                }
                .font(.system(size: 10.5, design: .monospaced))

                Text(theme.name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color(hex: theme.foreground))
                    .lineLimit(1)
            }
            .padding(9)
            .frame(width: 132, alignment: .leading)
            .background(Color(hex: theme.editorBackground))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(isSelected ? Color(hex: theme.accent) : Color.secondary.opacity(0.28), lineWidth: isSelected ? 2 : 1)
            )
            .cornerRadius(10)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func shortcutRow(_ keys: String, _ desc: String) -> some View {
        HStack {
            Text(desc)
                .font(.system(size: 13))
            Spacer()
            Text(keys)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(5)
        }
    }
}

// MARK: - Isolated Privacy & Background AI Toggle Rows (Zero Parent Churn)

private struct SettingsPrivacyBlurToggleRow: View {
    @ObservedObject private var vault = BiometricVaultService.shared
    let title: String
    let caption: String

    var body: some View {
        Toggle(isOn: $vault.isPrivacyBlurEnabled) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "eye.slash")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.accentColor)
                    .frame(width: 22, alignment: .center)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                    Text(caption)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
    }
}

private struct SettingsBackgroundAIToggleRow: View {
    @ObservedObject private var backgroundCoordinator = AgentBackgroundCoordinator.shared
    let title: String
    let caption: String

    var body: some View {
        Toggle(isOn: $backgroundCoordinator.enableBackgroundExecution) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.accentColor)
                    .frame(width: 22, alignment: .center)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                    Text(caption)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
    }
}

private struct CloudPasswordLogin: View {
    @ObservedObject var cloud: CloudAccountService
    @State private var identifier = ""
    @State private var accountFlow: PasswordFlow?
    @State private var notice = ""
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(L10n.tr("Email hoặc tên người dùng", "Email or username"), text: $identifier)
                .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
            SecureField(L10n.tr("Mật khẩu", "Password"), text: $password)
                .textContentType(.password)
            Button(L10n.tr("Đăng nhập", "Sign in")) {
                notice = ""
                let value = password
                password = ""
                Task { @MainActor in
                    _ = await cloud.signInWithPassword(identifier: identifier, password: value)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(identifier.isEmpty || password.isEmpty || cloud.isAuthenticating)
            HStack {
                Button(L10n.tr("Tạo tài khoản", "Register")) { accountFlow = .register }
                Spacer()
                Button(L10n.tr("Quên mật khẩu", "Forgot password")) { accountFlow = .reset }
            }.font(.caption).buttonStyle(.borderless).disabled(cloud.isAuthenticating)
            if !notice.isEmpty { Text(notice).font(.caption) }
        }.textFieldStyle(.roundedBorder)
        .sheet(item: $accountFlow) { flow in
            CloudPasswordForm(cloud: cloud, flow: flow) { email in
                password = ""
                identifier = email
                notice = L10n.tr("Đã xác minh. Hãy đăng nhập bằng mật khẩu mới.", "Verified. Sign in with your new password.")
                accountFlow = nil
            }
        }
    }
}


private struct CloudProfileAvatar: View {
    let address: String
    var body: some View {
        AsyncImage(url: address.isEmpty ? nil : URL(string: address)) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Image(systemName: "person.crop.circle.fill.badge.checkmark")
                    .font(.system(size: 26)).foregroundColor(.green)
            }
        }.frame(width: 34, height: 34).clipShape(Circle())
    }
}

private enum PasswordFlow: String, Identifiable {
    case register, reset
    var id: String { rawValue }
}

private struct CloudPasswordForm: View {
    @ObservedObject var cloud: CloudAccountService
    let flow: PasswordFlow
    let complete: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var code = ""
    @State private var username = ""
    @State private var password = ""
    @State private var repeated = ""
    @State private var sent = false
    @State private var error = ""
    @State private var cooldown = 0
    private var registering: Bool { flow == .register }
    private var title: String {
        registering ? L10n.tr("Tạo tài khoản", "Register") : L10n.tr("Đặt lại mật khẩu", "Reset password")
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField("Email", text: $email).keyboardType(.emailAddress).textContentType(.emailAddress)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(sent)
                    if sent {
                        Text(L10n.tr("Mã trong email có hiệu lực 10 phút. Kiểm tra cả thư rác.", "Your email code expires in 10 minutes. Check spam too.")).font(.caption)
                        TextField(L10n.tr("Mã 8 số", "8-digit code"), text: $code)
                            .keyboardType(.numberPad).textContentType(.oneTimeCode)
                        Button(cooldown > 0 ? L10n.tr("Gửi lại sau", "Resend in") + " \(cooldown)s" : L10n.tr("Gửi lại mã", "Resend code")) {
                            submit(confirm: false)
                        }.disabled(cooldown > 0)
                        Button(L10n.tr("Đổi email", "Change email")) {
                            sent = false
                            code = ""
                            password = ""
                            repeated = ""
                            error = ""
                        }
                    }
                }
                if sent {
                    Section {
                        if registering {
                            TextField(L10n.tr("Tên người dùng", "Username"), text: $username)
                                .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                            Text(L10n.tr("3–29 ký tự gồm chữ Latin, số, - hoặc _. Bắt đầu bằng chữ hoặc số.", "3–29 Latin letters, digits, - or _. Start with a letter or digit.")).font(.caption)
                        }
                        SecureField(L10n.tr("Mật khẩu mới", "New password"), text: $password).textContentType(.newPassword)
                        SecureField(L10n.tr("Nhập lại mật khẩu", "Repeat password"), text: $repeated).textContentType(.newPassword)
                        Text(L10n.tr("Mật khẩu từ 15 đến 128 ký tự.", "Use 15 to 128 characters.")).font(.caption)
                    }
                }
                Section {
                    if !error.isEmpty { Text(error).foregroundColor(.red) }
                    if cloud.isAuthenticating { ProgressView() }
                    Button(sent ? title : L10n.tr("Gửi mã qua email", "Email a code")) { submit(confirm: sent) }
                        .disabled(!email.contains("@") || (sent && (code.count != 8 || (registering && username.isEmpty))))
                }
                if let url = URL(string: "https://3012.kaydus.xyz/login/?mode=" + flow.rawValue) {
                    Link(L10n.tr("Tiếp tục trên web", "Continue on web"), destination: url)
                }
            }
            .disabled(cloud.isAuthenticating)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Hủy", "Cancel")) { dismiss() }.disabled(cloud.isAuthenticating)
                }
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(cloud.isAuthenticating)
        .task(id: cooldown) {
            guard cooldown > 0 else { return }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if !Task.isCancelled { cooldown -= 1 }
        }
    }

    private func submit(confirm: Bool) {
        guard !cloud.isAuthenticating else { return }
        if confirm && password != repeated {
            error = L10n.tr("Mật khẩu không khớp.", "Passwords do not match.")
            return
        }
        if confirm && (password.unicodeScalars.count < 15 || password.utf16.count > 128) {
            error = L10n.tr("Kiểm tra độ dài mật khẩu.", "Check the password length.")
            return
        }
        error = ""
        Task { @MainActor in
            do {
                try await cloud.updatePasswordAccount(email: email, registering: registering,
                    code: confirm ? code : nil, username: username, password: password)
                code = ""
                if confirm {
                    password = ""
                    repeated = ""
                    complete(email)
                } else {
                    sent = true
                    cooldown = 60
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}
