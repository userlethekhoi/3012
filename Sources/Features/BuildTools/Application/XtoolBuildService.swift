import Darwin
import Foundation
import SwiftUI
import ZIPFoundation

public enum XtoolBuildMode: String, CaseIterable, Identifiable, Codable {
    case privateSSHVPS = "privateSSHVPS"
    case offlineGitHubActions = "offlineGitHubActions"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .privateSSHVPS:
            return L10n.tr("VPS SSH Cá nhân (xtool CLI)", "Private SSH VPS (xtool CLI)")
        case .offlineGitHubActions:
            return L10n.tr("GitHub Actions + Đóng gói .zip", "GitHub Actions + .zip Export")
        }
    }

    public var subtitle: String {
        switch self {
        case .privateSSHVPS:
            return L10n.tr(
                "Đẩy SwiftPM + xtool.yml lên VPS Linux/macOS qua SSH để build .ipa trực tiếp",
                "Push SwiftPM + xtool.yml to your SSH VPS to compile .ipa via xtool"
            )
        case .offlineGitHubActions:
            return L10n.tr(
                "Sinh sẵn .github/workflows/build-xtool-ipa.yml & gói .zip sạch trong packages/",
                "Generate .github/workflows/build-xtool-ipa.yml & export clean .zip in packages/"
            )
        }
    }
}

public enum XtoolTemplateKind: String, CaseIterable, Identifiable {
    case swiftUIApp = "swiftUIApp"
    case swiftUIWidgetExtension = "swiftUIWidgetExtension"
    case modMenuHostApp = "modMenuHostApp"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .swiftUIApp:
            return L10n.tr("SwiftUI iOS App (xtool + SwiftPM)", "SwiftUI iOS App (xtool + SwiftPM)")
        case .swiftUIWidgetExtension:
            return L10n.tr("SwiftUI App + Widget Extension", "SwiftUI App + Widget Extension")
        case .modMenuHostApp:
            return L10n.tr("Host App + Runtime .dylib Loader (Non-JB)", "Host App + Runtime .dylib Loader (Non-JB)")
        }
    }

    public var summary: String {
        switch self {
        case .swiftUIApp:
            return L10n.tr(
                "Cấu trúc chuẩn xtool: Package.swift (.library) + xtool.yml (version: 1) + SwiftUI App không cần Xcode.",
                "Standard xtool layout: Package.swift (.library) + xtool.yml (version: 1) + SwiftUI App without Xcode."
            )
        case .swiftUIWidgetExtension:
            return L10n.tr(
                "Kèm thêm target Widget Extension trong Package.swift và mục extensions: trong xtool.yml.",
                "Adds a secondary Widget Extension target in Package.swift wired under extensions: in xtool.yml."
            )
        case .modMenuHostApp:
            return L10n.tr(
                "Ứng dụng SwiftUI kèm bộ nạp dlopen(\"Frameworks/ModMenu.dylib\") phục vụ test tweak/mod Non-JB.",
                "SwiftUI host app with runtime dlopen(\"Frameworks/ModMenu.dylib\") loader for Non-JB tweak testing."
            )
        }
    }
}

public struct XtoolArtifactItem: Identifiable, Equatable {
    public let id: String
    public let name: String
    public let size: Int64
    public let localURL: URL

    public init(name: String, size: Int64, localURL: URL) {
        self.id = localURL.path
        self.name = name
        self.size = size
        self.localURL = localURL
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

public struct XtoolManifestSummary: Equatable {
    public var productName: String
    public var bundleID: String
    public var infoPath: String
    public var entitlementsPath: String
    public var hasXtoolYML: Bool
    public var hasPackageSwift: Bool
    public var extensionsCount: Int

    public init(
        productName: String = "",
        bundleID: String = "",
        infoPath: String = "",
        entitlementsPath: String = "",
        hasXtoolYML: Bool = false,
        hasPackageSwift: Bool = false,
        extensionsCount: Int = 0
    ) {
        self.productName = productName
        self.bundleID = bundleID
        self.infoPath = infoPath
        self.entitlementsPath = entitlementsPath
        self.hasXtoolYML = hasXtoolYML
        self.hasPackageSwift = hasPackageSwift
        self.extensionsCount = extensionsCount
    }
}

public struct XtoolInjectionOptions: Sendable {
    public var bundleIDOverride: String
    public var displayNameOverride: String
    public var stripOldCodeSignature: Bool

    public init(
        bundleIDOverride: String = "",
        displayNameOverride: String = "",
        stripOldCodeSignature: Bool = true
    ) {
        self.bundleIDOverride = bundleIDOverride
        self.displayNameOverride = displayNameOverride
        self.stripOldCodeSignature = stripOldCodeSignature
    }
}

public enum XtoolMachOPatchStatus: Equatable, Sendable {
    case inserted(sliceCount: Int, loadPath: String)
    case alreadyPresent(loadPath: String)
}

public enum XtoolInjectionError: LocalizedError {
    case invalidIPA(String)
    case dylibNotFound(String)
    case executableMissing(String)
    case invalidMachO(String)
    case insufficientHeaderPadding(available: Int, required: Int)
    case packagingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidIPA(let msg): return msg
        case .dylibNotFound(let msg): return msg
        case .executableMissing(let msg): return msg
        case .invalidMachO(let msg): return msg
        case .insufficientHeaderPadding(let available, let required):
            return L10n.tr(
                "Không đủ khoảng trống header Mach-O để chèn LC_LOAD_DYLIB (còn \(available) bytes, cần \(required) bytes).",
                "Insufficient Mach-O header padding for LC_LOAD_DYLIB (available: {0} bytes, required: {1} bytes).", values: ["\(available)", "\(required)"])
        case .packagingFailed(let msg): return msg
        }
    }
}

@MainActor
public final class XtoolBuildService: ObservableObject {
    @Published public var buildMode: XtoolBuildMode {
        didSet { UserDefaults.standard.set(buildMode.rawValue, forKey: "3012.xtool.buildMode") }
    }
    @Published public var overrideBundleID: String {
        didSet { UserDefaults.standard.set(overrideBundleID, forKey: "3012.xtool.overrideBundleID") }
    }
    @Published public var overrideDisplayName: String {
        didSet { UserDefaults.standard.set(overrideDisplayName, forKey: "3012.xtool.overrideDisplayName") }
    }
    @Published public var stripOldCodeSignature: Bool {
        didSet { UserDefaults.standard.set(stripOldCodeSignature, forKey: "3012.xtool.stripSignature") }
    }

    @Published public private(set) var isBuilding: Bool = false
    @Published public private(set) var isInjecting: Bool = false
    @Published public private(set) var buildStatusText: String = "Sẵn sàng build xtool / Non-JB .ipa"
    @Published public var buildLog: String = ""
    @Published public private(set) var downloadedArtifacts: [XtoolArtifactItem] = []

    private final class XtoolTaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: Task<Void, Never>?

        func set(_ newTask: Task<Void, Never>?) {
            lock.lock()
            let previous = task
            task = newTask
            lock.unlock()
            previous?.cancel()
        }

        func cancelAndClear() {
            lock.lock()
            let current = task
            task = nil
            lock.unlock()
            current?.cancel()
        }
    }

    private let taskBox = XtoolTaskBox()
    private var buildGeneration: Int = 0

    public init() {
        if let rawMode = UserDefaults.standard.string(forKey: "3012.xtool.buildMode"),
           let mode = XtoolBuildMode(rawValue: rawMode) {
            self.buildMode = mode
        } else {
            self.buildMode = .offlineGitHubActions
        }
        self.overrideBundleID = UserDefaults.standard.string(forKey: "3012.xtool.overrideBundleID") ?? ""
        self.overrideDisplayName = UserDefaults.standard.string(forKey: "3012.xtool.overrideDisplayName") ?? ""
        if UserDefaults.standard.object(forKey: "3012.xtool.stripSignature") != nil {
            self.stripOldCodeSignature = UserDefaults.standard.bool(forKey: "3012.xtool.stripSignature")
        } else {
            self.stripOldCodeSignature = true
        }
    }

    deinit {
        taskBox.cancelAndClear()
    }

    // MARK: - Workspace Detection & Inspection
    public func isXtoolWorkspace(_ rootURL: URL) -> Bool {
        let fm = FileManager.default
        let xtoolYML = rootURL.appendingPathComponent("xtool.yml")
        if fm.fileExists(atPath: xtoolYML.path) {
            return true
        }
        let pkgSwift = rootURL.appendingPathComponent("Package.swift")
        if fm.fileExists(atPath: pkgSwift.path),
           let pkgText = Self.readBoundedRegularUTF8String(at: pkgSwift, maxBytes: 4 * 1024 * 1024) {
            if pkgText.contains(".iOS(") || pkgText.contains("SwiftUI") || pkgText.contains("UIKit") {
                return true
            }
            let sourcesDir = rootURL.appendingPathComponent("Sources", isDirectory: true)
            if fm.fileExists(atPath: sourcesDir.path) {
                return true
            }
        }
        return false
    }

    public func inspectWorkspace(_ rootURL: URL) -> XtoolManifestSummary {
        let fm = FileManager.default
        let xtoolURL = rootURL.appendingPathComponent("xtool.yml")
        let packageURL = rootURL.appendingPathComponent("Package.swift")
        var summary = XtoolManifestSummary(
            hasXtoolYML: fm.fileExists(atPath: xtoolURL.path),
            hasPackageSwift: fm.fileExists(atPath: packageURL.path)
        )

        if let ymlText = Self.readBoundedRegularUTF8String(at: xtoolURL, maxBytes: 4 * 1024 * 1024) {
            let lines = ymlText.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            var inExtensions = false
            var extCount = 0
            for rawLine in lines {
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
                let isIndented = rawLine.hasPrefix(" ") || rawLine.hasPrefix("\t")

                if !isIndented {
                    inExtensions = trimmed.hasPrefix("extensions:")
                } else if inExtensions && trimmed.hasPrefix("- product:") {
                    extCount += 1
                }

                if !isIndented, let val = Self.yamlScalarValue(forKey: "product", in: trimmed) {
                    summary.productName = val
                } else if !isIndented, let val = Self.yamlScalarValue(forKey: "bundleID", in: trimmed) {
                    summary.bundleID = val
                } else if !isIndented, let val = Self.yamlScalarValue(forKey: "infoPath", in: trimmed) {
                    summary.infoPath = val
                } else if !isIndented, let val = Self.yamlScalarValue(forKey: "entitlementsPath", in: trimmed) {
                    summary.entitlementsPath = val
                }
            }
            summary.extensionsCount = extCount
        }

        if summary.productName.isEmpty,
           let pkgText = Self.readBoundedRegularUTF8String(at: packageURL, maxBytes: 4 * 1024 * 1024) {
            let libraries = Self.extractSwiftPackageLibraryNames(from: pkgText)
            if let first = libraries.first {
                summary.productName = first
            } else if let pkgName = Self.extractSwiftPackageName(from: pkgText) {
                summary.productName = pkgName
            }
        }
        return summary
    }

    public func refreshLocalPackages(in workspaceRoot: URL) {
        let packagesDir = workspaceRoot.appendingPathComponent("packages", isDirectory: true)
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: packagesDir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            downloadedArtifacts = []
            return
        }

        let valid = urls.compactMap { url -> XtoolArtifactItem? in
            let lower = url.lastPathComponent.lowercased()
            guard lower.hasSuffix(".ipa") || lower.hasSuffix(".dylib") || lower.hasSuffix(".zip") else {
                return nil
            }
            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            return XtoolArtifactItem(name: url.lastPathComponent, size: size, localURL: url)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        downloadedArtifacts = valid
    }

    // MARK: - 1-Tap xtool Project Scaffolding
    @discardableResult
    public func scaffoldTemplate(
        kind: XtoolTemplateKind,
        appName rawName: String,
        bundleID rawBundleID: String,
        in workspace: WorkspaceManager
    ) -> URL? {
        let cleanName = Self.sanitizeSwiftIdentifier(rawName, fallback: "App3012")
        let cleanBundleID = rawBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "com.dev.\(cleanName.lowercased())"
            : rawBundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let root = workspace.rootURL
        let workflowYML = Self.githubWorkflowTemplate(productName: cleanName)
        var files: [(relPath: String, content: String)] = []
        var primaryFile = "Sources/\(cleanName)/\(cleanName)App.swift"

        switch kind {
        case .swiftUIApp:
            let packageSwift = """
            // swift-tools-version: 5.10
            import PackageDescription

            let package = Package(
                name: "\(cleanName)",
                platforms: [
                    .iOS(.v15)
                ],
                products: [
                    // xtool builds apps from .library products instead of executable targets
                    .library(name: "\(cleanName)", targets: ["\(cleanName)"])
                ],
                targets: [
                    .target(name: "\(cleanName)")
                ]
            )
            """

            let xtoolYML = """
            version: 1
            bundleID: \(cleanBundleID)
            product: \(cleanName)
            infoPath: Info.plist
            """

            let infoPlist = Self.standardAppInfoPlist(displayName: cleanName)

            let appSwift = """
            import SwiftUI

            @main
            struct \(cleanName)App: App {
                var body: some Scene {
                    WindowGroup {
                        ContentView()
                    }
                }
            }
            """

            let contentSwift = """
            import SwiftUI

            struct ContentView: View {
                @State private var tapCount: Int = 0

                var body: some View {
                    NavigationView {
                        VStack(spacing: 16) {
                            Image(systemName: "hammer.circle.fill")
                                .font(.system(size: 56))
                                .foregroundColor(.blue)
                            Text("\(cleanName)")
                                .font(.title.bold())
                            Text("Built with 3012 IDE + xtool SwiftPM")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            Button("Tap Count: \\(tapCount)") {
                                tapCount += 1
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding()
                        .navigationTitle("\(cleanName)")
                    }
                    .navigationViewStyle(.stack)
                }
            }
            """

            files = [
                ("Package.swift", packageSwift + "\n"),
                ("xtool.yml", xtoolYML + "\n"),
                ("Info.plist", infoPlist + "\n"),
                ("Sources/\(cleanName)/\(cleanName)App.swift", appSwift + "\n"),
                ("Sources/\(cleanName)/ContentView.swift", contentSwift + "\n"),
                (".github/workflows/build-xtool-ipa.yml", workflowYML)
            ]

        case .swiftUIWidgetExtension:
            let widgetName = "\(cleanName)Widget"
            let packageSwift = """
            // swift-tools-version: 5.10
            import PackageDescription

            let package = Package(
                name: "\(cleanName)",
                platforms: [
                    .iOS(.v15)
                ],
                products: [
                    .library(name: "\(cleanName)", targets: ["\(cleanName)"]),
                    .library(name: "\(widgetName)", targets: ["\(widgetName)"])
                ],
                targets: [
                    .target(name: "\(cleanName)"),
                    .target(name: "\(widgetName)")
                ]
            )
            """

            let xtoolYML = """
            version: 1
            bundleID: \(cleanBundleID)
            product: \(cleanName)
            infoPath: Info.plist
            extensions:
              - product: \(widgetName)
                infoPath: \(widgetName)-Info.plist
            """

            let appPlist = Self.standardAppInfoPlist(displayName: cleanName)
            let widgetPlist = Self.widgetExtensionInfoPlist(extensionName: widgetName)

            let appSwift = """
            import SwiftUI

            @main
            struct \(cleanName)App: App {
                var body: some Scene {
                    WindowGroup {
                        ContentView()
                    }
                }
            }
            """

            let contentSwift = """
            import SwiftUI

            struct ContentView: View {
                var body: some View {
                    VStack(spacing: 12) {
                        Image(systemName: "square.grid.2x2.fill")
                            .font(.system(size: 48))
                            .foregroundColor(.indigo)
                        Text("\(cleanName) + Widget")
                            .font(.title2.bold())
                        Text("Check your Home Screen widgets after installing via xtool.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding()
                }
            }
            """

            let widgetSwift = """
            import WidgetKit
            import SwiftUI

            struct StatusEntry: TimelineEntry {
                let date: Date
            }

            struct StatusProvider: TimelineProvider {
                func placeholder(in context: Context) -> StatusEntry {
                    StatusEntry(date: .now)
                }

                func getSnapshot(in context: Context, completion: @escaping (StatusEntry) -> Void) {
                    completion(StatusEntry(date: .now))
                }

                func getTimeline(in context: Context, completion: @escaping (Timeline<StatusEntry>) -> Void) {
                    let next = Calendar.current.date(byAdding: .minute, value: 30, to: .now) ?? .now
                    completion(Timeline(entries: [StatusEntry(date: .now)], policy: .after(next)))
                }
            }

            private struct WidgetContainerCompatModifier: ViewModifier {
                func body(content: Content) -> some View {
                    if #available(iOS 17.0, *) {
                        content.containerBackground(Color.clear, for: .widget)
                    } else {
                        content.padding(8)
                    }
                }
            }

            @main
            struct \(widgetName): Widget {
                var body: some WidgetConfiguration {
                    StaticConfiguration(kind: "\(widgetName)", provider: StatusProvider()) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(cleanName)")
                                .font(.headline)
                            Text(entry.date, style: .time)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .modifier(WidgetContainerCompatModifier())
                    }
                    .configurationDisplayName("\(cleanName) Widget")
                    .description("Built with xtool & 3012 IDE.")
                }
            }
            """

            files = [
                ("Package.swift", packageSwift + "\n"),
                ("xtool.yml", xtoolYML + "\n"),
                ("Info.plist", appPlist + "\n"),
                ("\(widgetName)-Info.plist", widgetPlist + "\n"),
                ("Sources/\(cleanName)/\(cleanName)App.swift", appSwift + "\n"),
                ("Sources/\(cleanName)/ContentView.swift", contentSwift + "\n"),
                ("Sources/\(widgetName)/\(widgetName).swift", widgetSwift + "\n"),
                (".github/workflows/build-xtool-ipa.yml", workflowYML)
            ]

        case .modMenuHostApp:
            let packageSwift = """
            // swift-tools-version: 5.10
            import PackageDescription

            let package = Package(
                name: "\(cleanName)",
                platforms: [
                    .iOS(.v15)
                ],
                products: [
                    .library(name: "\(cleanName)", targets: ["\(cleanName)"])
                ],
                targets: [
                    .target(name: "\(cleanName)")
                ]
            )
            """

            let xtoolYML = """
            version: 1
            bundleID: \(cleanBundleID)
            product: \(cleanName)
            infoPath: Info.plist
            """

            let infoPlist = Self.standardAppInfoPlist(displayName: cleanName)

            let appSwift = """
            import SwiftUI
            import Darwin

            @main
            struct \(cleanName)App: App {
                init() {
                    DylibRuntimeLoader.loadDefaultEmbeddedDylib()
                }

                var body: some Scene {
                    WindowGroup {
                        HostControlView()
                    }
                }
            }

            enum DylibRuntimeLoader {
                @discardableResult
                static func loadDefaultEmbeddedDylib() -> String {
                    let candidates = [
                        Bundle.main.privateFrameworksPath.map { "\\($0)/ModMenu.dylib" },
                        Bundle.main.bundlePath + "/Frameworks/ModMenu.dylib"
                    ].compactMap { $0 }

                    for path in candidates where FileManager.default.fileExists(atPath: path) {
                        if dlopen(path, RTLD_NOW) != nil {
                            return "Loaded \\(URL(fileURLWithPath: path).lastPathComponent)"
                        } else if let err = dlerror() {
                            return "dlopen error: \\(String(cString: err))"
                        }
                    }
                    return "No embedded Frameworks/ModMenu.dylib found (use 3012 Dylib Injector after build)"
                }
            }

            struct HostControlView: View {
                @State private var statusMessage: String = DylibRuntimeLoader.loadDefaultEmbeddedDylib()

                var body: some View {
                    VStack(spacing: 14) {
                        Image(systemName: "wrench.and.screwdriver.fill")
                            .font(.system(size: 46))
                            .foregroundColor(.orange)
                        Text("\(cleanName) Non-JB Host")
                            .font(.title2.bold())
                        Text(statusMessage)
                            .font(.caption.monospaced())
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Retry dlopen") {
                            statusMessage = DylibRuntimeLoader.loadDefaultEmbeddedDylib()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding()
                }
            }
            """
            primaryFile = "Sources/\(cleanName)/\(cleanName)App.swift"
            files = [
                ("Package.swift", packageSwift + "\n"),
                ("xtool.yml", xtoolYML + "\n"),
                ("Info.plist", infoPlist + "\n"),
                (primaryFile, appSwift + "\n"),
                (".github/workflows/build-xtool-ipa.yml", workflowYML)
            ]
        }

        let fm = FileManager.default
        for entry in files {
            let components = entry.relPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard let fileName = components.last else { continue }
            let parentDirs = Array(components.dropLast())
            guard let dest = Self.prepareSafeWorkspaceWriteTarget(
                workspaceRoot: root,
                relativeDirectories: parentDirs,
                fileName: fileName
            ) else {
                buildStatusText = "Từ chối ghi đè symlink hoặc đường dẫn không hợp lệ: \(entry.relPath)"
                continue
            }
            do {
                try entry.content.write(to: dest, atomically: true, encoding: .utf8)
                syncOpenTab(in: workspace, fileURL: dest, content: entry.content)
                if !workspace.suppressOutboundSyncEvents {
                    workspace.onWorkspaceMutation?(.upsertFile(relativePath: entry.relPath, content: entry.content))
                }
            } catch {
                buildStatusText = "Không ghi được \(entry.relPath): \(error.localizedDescription)"
            }
        }
        workspace.reloadTree()
        workspace.onFileSavedOrChanged?()

        let primaryURL = root.appendingPathComponent(primaryFile)
        if fm.fileExists(atPath: primaryURL.path) {
            workspace.openFile(at: primaryURL)
            return primaryURL
        }
        return nil
    }

    // MARK: - Sync xtool.yml <-> Package.swift
    @discardableResult
    public func syncXtoolManifests(in workspace: WorkspaceManager, isEnglish: Bool = false) -> String {
        let fm = FileManager.default
        let rootURL = workspace.rootURL.standardizedFileURL
        let packageURL = rootURL.appendingPathComponent("Package.swift")
        let xtoolURL = rootURL.appendingPathComponent("xtool.yml")

        guard fm.fileExists(atPath: packageURL.path),
              let pkgContent = Self.readBoundedRegularUTF8String(at: packageURL, maxBytes: 4 * 1024 * 1024) else {
            return isEnglish
                ? "Package.swift not found in project root."
                : "Chưa tìm thấy Package.swift ở thư mục gốc."
        }

        let libraryProducts = Self.extractSwiftPackageLibraryNames(from: pkgContent)
        let packageName = Self.extractSwiftPackageName(from: pkgContent) ?? rootURL.lastPathComponent
        let primaryProduct = libraryProducts.first ?? Self.sanitizeSwiftIdentifier(packageName, fallback: "App3012")
        let cleanBundleID = "com.dev.\(primaryProduct.lowercased())"

        if !fm.fileExists(atPath: xtoolURL.path) {
            var generatedLines = [
                "version: 1",
                "bundleID: \(cleanBundleID)",
                "product: \(primaryProduct)"
            ]
            if fm.fileExists(atPath: rootURL.appendingPathComponent("Info.plist").path) {
                generatedLines.append("infoPath: Info.plist")
            }
            if libraryProducts.count > 1 {
                generatedLines.append("extensions:")
                for extProduct in libraryProducts.dropFirst() {
                    generatedLines.append("  - product: \(extProduct)")
                    generatedLines.append("    infoPath: \(extProduct)-Info.plist")
                }
            }
            let generatedText = generatedLines.joined(separator: "\n") + "\n"
            guard Self.isSafeNonSymlinkWriteTarget(xtoolURL) else {
                return isEnglish
                    ? "Refused to write xtool.yml because target is a symlink or non-regular file."
                    : "Từ chối ghi xtool.yml vì đích là symlink hoặc không phải tệp thường."
            }
            do {
                try generatedText.write(to: xtoolURL, atomically: true, encoding: .utf8)
                syncOpenTab(in: workspace, fileURL: xtoolURL, content: generatedText)
                workspace.reloadTree()
                workspace.onFileSavedOrChanged?()
                if !workspace.suppressOutboundSyncEvents {
                    workspace.onWorkspaceMutation?(.upsertFile(relativePath: "xtool.yml", content: generatedText))
                }
                return isEnglish
                    ? "Created xtool.yml for product '\(primaryProduct)' (\(libraryProducts.count) library target(s))."
                    : "Đã khởi tạo xtool.yml cho product '\(primaryProduct)' (\(libraryProducts.count) thư viện)."
            } catch {
                return isEnglish
                    ? "Failed to write xtool.yml: \(error.localizedDescription)"
                    : "Không ghi được xtool.yml: \(error.localizedDescription)"
            }
        }

        guard let rawYAML = Self.readBoundedRegularUTF8String(at: xtoolURL, maxBytes: 4 * 1024 * 1024) else {
            return isEnglish ? "Failed to read xtool.yml." : "Không đọc được xtool.yml."
        }

        var lines = rawYAML.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var hasVersion = false
        var hasProduct = false
        var hasBundleID = false

        for idx in lines.indices {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let isIndented = line.hasPrefix(" ") || line.hasPrefix("\t")
            guard !isIndented else { continue }

            if trimmed.hasPrefix("version:") {
                hasVersion = true
            } else if trimmed.hasPrefix("product:") {
                hasProduct = true
                if !libraryProducts.isEmpty {
                    let current = Self.yamlScalarValue(forKey: "product", in: trimmed) ?? ""
                    if !libraryProducts.contains(current) {
                        lines[idx] = "product: \(primaryProduct)"
                    }
                }
            } else if trimmed.hasPrefix("bundleID:") {
                hasBundleID = true
            }
        }

        if !hasVersion { lines.insert("version: 1", at: 0) }
        if !hasBundleID { lines.append("bundleID: \(cleanBundleID)") }
        if !hasProduct { lines.append("product: \(primaryProduct)") }

        let updatedYAML = lines.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
        guard Self.isSafeNonSymlinkWriteTarget(xtoolURL) else {
            return isEnglish
                ? "Refused to update xtool.yml because target is a symlink or non-regular file."
                : "Từ chối cập nhật xtool.yml vì đích là symlink hoặc không phải tệp thường."
        }
        do {
            try updatedYAML.write(to: xtoolURL, atomically: true, encoding: .utf8)
            syncOpenTab(in: workspace, fileURL: xtoolURL, content: updatedYAML)
            workspace.reloadTree()
            workspace.onFileSavedOrChanged?()
            if !workspace.suppressOutboundSyncEvents {
                workspace.onWorkspaceMutation?(.upsertFile(relativePath: "xtool.yml", content: updatedYAML))
            }
            return isEnglish
                ? "Synced xtool.yml with Package.swift (product: \(primaryProduct))."
                : "Đã đồng bộ xtool.yml với Package.swift (product: \(primaryProduct))."
        } catch {
            return isEnglish
                ? "Failed to update xtool.yml: \(error.localizedDescription)"
                : "Không cập nhật được xtool.yml: \(error.localizedDescription)"
        }
    }

    // MARK: - Build Orchestration (VPS SSH & Offline GitHub Actions)
    public func startBuild(
        workspaceRoot: URL,
        sshService: SSHWorkspaceService,
        runner: CodeRunnerService,
        onWorkspaceChanged: @escaping () -> Void
    ) {
        guard !isBuilding else { return }
        taskBox.cancelAndClear()
        buildGeneration &+= 1
        let gen = buildGeneration

        isBuilding = true
        buildLog = "[3012 xtool] Chuẩn bị dự án SwiftPM từ \(workspaceRoot.lastPathComponent)...\n"
        buildStatusText = "Đang chuẩn bị xtool build..."
        runner.consoleOutput = buildLog

        let task = Task { [weak self] () -> Void in
            guard let self else { return }
            defer {
                if self.buildGeneration == gen {
                    self.isBuilding = false
                    self.refreshLocalPackages(in: workspaceRoot)
                    onWorkspaceChanged()
                }
            }

            switch self.buildMode {
            case .privateSSHVPS:
                await self.buildViaPrivateSSHVPS(
                    workspaceRoot: workspaceRoot,
                    sshService: sshService,
                    runner: runner,
                    onWorkspaceChanged: onWorkspaceChanged
                )
            case .offlineGitHubActions:
                await self.exportOfflineGitHubPackage(
                    workspaceRoot: workspaceRoot,
                    runner: runner,
                    onWorkspaceChanged: onWorkspaceChanged
                )
            }
        }
        taskBox.set(task)
    }

    public func cancelBuild() {
        buildGeneration &+= 1
        taskBox.cancelAndClear()
        isBuilding = false
        buildStatusText = "Đã huỷ build xtool."
        appendLog("\n[3012 xtool] Người dùng đã huỷ tiến trình build.\n", runner: nil)
    }

    private func buildViaPrivateSSHVPS(
        workspaceRoot: URL,
        sshService: SSHWorkspaceService,
        runner: CodeRunnerService,
        onWorkspaceChanged: @escaping () -> Void
    ) async {
        guard !Task.isCancelled else { return }
        guard sshService.isConnected else {
            appendLog("[3012 xtool] Chưa kết nối SSH VPS. Hãy đăng nhập VPS trước.\n", runner: runner)
            buildStatusText = "Chưa kết nối SSH VPS"
            return
        }
        guard let zipData = await Task.detached(priority: .userInitiated, operation: { () -> Data? in
            Self.createCleanXtoolZipData(workspaceRoot: workspaceRoot)
        }).value else {
            if !Task.isCancelled {
                appendLog("[3012 xtool] Không thể nén dự án xtool.\n", runner: runner)
                buildStatusText = "Lỗi nén .zip"
            }
            return
        }
        guard !Task.isCancelled else { return }

        let remoteDir = "/tmp/3012_xtool_\(String(UUID().uuidString.prefix(8)))"
        buildStatusText = "Đang tải mã nguồn qua SFTP lên VPS..."
        appendLog("[3012 xtool] Đang tải dự án qua SFTP & biên dịch trên VPS (\(sshService.connectedProfile?.host ?? "VPS"))...\n", runner: runner)

        let prepOut = await sshService.executeCommandOnVPS("rm -rf '\(remoteDir)' && mkdir -p '\(remoteDir)/src'")
        guard !Task.isCancelled else { return }
        if prepOut.contains("[Process exited with code") || prepOut.hasPrefix("[SSH Error]") {
            appendLog(prepOut + "\n", runner: runner)
            buildStatusText = "Không tạo được thư mục tạm trên VPS"
            return
        }

        do {
            try await sshService.uploadDataViaSFTP(data: zipData, remotePath: "\(remoteDir)/proj.zip")
        } catch {
            if Task.isCancelled { return }
            _ = await sshService.executeCommandOnVPS("rm -rf '\(remoteDir)'")
            appendLog("[3012 xtool] Lỗi upload SFTP: \(error.localizedDescription)\n", runner: runner)
            buildStatusText = "Lỗi upload SFTP"
            return
        }
        guard !Task.isCancelled else { return }

        buildStatusText = "Đang chạy xtool build trên VPS..."
        let script = """
        cd '\(remoteDir)' && \
        unzip -qq -o proj.zip -d src && \
        MF=$(find src -maxdepth 4 -type f -name xtool.yml | head -n 1) && \
        [ -z "$MF" ] && MF=$(find src -maxdepth 4 -type f -name Package.swift | head -n 1); \
        [ -n "$MF" ] && PROJ=$(dirname "$MF") && \
        cd "$PROJ" && \
        if command -v xtool >/dev/null 2>&1; then \
          if xtool dev build --help >/dev/null 2>&1; then xtool dev build 2>&1; else xtool dev 2>&1; fi; \
        else \
          echo "[3012] xtool CLI not installed in PATH — fallback swift build --release" && swift build -c release 2>&1; \
        fi
        """

        let out = await sshService.executeCommandOnVPS(script)
        guard !Task.isCancelled else { return }
        appendLog(out + "\n", runner: runner)

        let findOut = await sshService.executeCommandOnVPS(
            "find '\(remoteDir)/src' -type f \\( -name '*.ipa' -o -name '*.dylib' \\) -print"
        )
        guard !Task.isCancelled else { return }
        let remoteArtifacts = findOut
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.hasPrefix(remoteDir) && ($0.hasSuffix(".ipa") || $0.hasSuffix(".dylib")) }

        if remoteArtifacts.isEmpty {
            _ = await sshService.executeCommandOnVPS("rm -rf '\(remoteDir)'")
            buildStatusText = "Chưa có .ipa đầu ra — kiểm tra log VPS"
            return
        }

        let canonWorkspaceRoot = WorkspaceManager.canonicalPath(workspaceRoot)
        guard Self.prepareSafePackagesDirectory(in: workspaceRoot) != nil else {
            appendLog("[3012 xtool] Từ chối ghi artifact vì thư mục packages/ chứa symlink hoặc thoát khỏi workspace.\n", runner: runner)
            _ = await sshService.executeCommandOnVPS("rm -rf '\(remoteDir)'")
            buildStatusText = "Lỗi thư mục packages/"
            return
        }
        var fetched: [String] = []
        for path in remoteArtifacts {
            if Task.isCancelled { return }
            let fileName = (path as NSString).lastPathComponent
            guard !fileName.isEmpty,
                  fileName != ".",
                  fileName != "..",
                  !fileName.contains("/"),
                  !fileName.contains("\\"),
                  !fileName.contains("\0") else { continue }
            if let decoded = try? await sshService.downloadDataViaSFTP(remotePath: path) {
                if Task.isCancelled { return }
                guard let safePackagesDir = Self.prepareSafePackagesDirectory(in: workspaceRoot) else {
                    appendLog("[3012 xtool] Từ chối ghi \(fileName): thư mục packages/ không hợp lệ.\n", runner: runner)
                    continue
                }
                let outURL = safePackagesDir.appendingPathComponent(fileName)
                guard Self.isSafeTargetInDirectory(outURL, canonicalRoot: canonWorkspaceRoot) else {
                    appendLog("[3012 xtool] Từ chối ghi \(fileName): đích chứa symlink hoặc thoát khỏi workspace.\n", runner: runner)
                    continue
                }
                do {
                    try decoded.write(to: outURL, options: .atomic)
                    fetched.append(fileName)
                } catch {
                    appendLog("[3012 xtool] Không ghi được \(fileName): \(error.localizedDescription)\n", runner: runner)
                }
            }
        }
        guard !Task.isCancelled else { return }
        _ = await sshService.executeCommandOnVPS("rm -rf '\(remoteDir)'")
        guard !Task.isCancelled else { return }

        if fetched.isEmpty {
            buildStatusText = "Không tải được file kết quả từ VPS"
        } else {
            let summary = fetched.joined(separator: ", ")
            appendLog("[3012 xtool] Đã tải về packages/: \(summary)\n", runner: runner)
            buildStatusText = "Thành công (VPS): \(summary)"
            onWorkspaceChanged()
        }
    }

    private func exportOfflineGitHubPackage(
        workspaceRoot: URL,
        runner: CodeRunnerService,
        onWorkspaceChanged: @escaping () -> Void
    ) async {
        guard !Task.isCancelled else { return }
        let summary = inspectWorkspace(workspaceRoot)
        let product = summary.productName.isEmpty ? workspaceRoot.lastPathComponent : summary.productName
        if let workflowPath = Self.prepareSafeWorkspaceWriteTarget(
            workspaceRoot: workspaceRoot,
            relativeDirectories: [".github", "workflows"],
            fileName: "build-xtool-ipa.yml"
        ) {
            try? Self.githubWorkflowTemplate(productName: product).write(to: workflowPath, atomically: true, encoding: .utf8)
        } else {
            appendLog("[3012 xtool] Từ chối ghi .github/workflows/build-xtool-ipa.yml vì chứa symlink hoặc thoát khỏi workspace.\n", runner: runner)
        }

        guard let zipData = await Task.detached(priority: .userInitiated, operation: { () -> Data? in
            Self.createCleanXtoolZipData(workspaceRoot: workspaceRoot)
        }).value else {
            if !Task.isCancelled {
                appendLog("[3012 xtool] Lỗi đóng gói .zip ngoại tuyến.\n", runner: runner)
                buildStatusText = "Lỗi nén .zip"
            }
            return
        }
        guard !Task.isCancelled else { return }

        let canonWorkspaceRoot = WorkspaceManager.canonicalPath(workspaceRoot)
        guard let packagesDir = Self.prepareSafePackagesDirectory(in: workspaceRoot) else {
            appendLog("[3012 xtool] Từ chối ghi .zip vì thư mục packages/ là symlink hoặc thoát khỏi workspace.\n", runner: runner)
            buildStatusText = "Lỗi ghi file"
            return
        }
        let archiveName = "\(workspaceRoot.lastPathComponent)-xtool.zip"
        let outURL = packagesDir.appendingPathComponent(archiveName)
        guard Self.isSafeTargetInDirectory(outURL, canonicalRoot: canonWorkspaceRoot) else {
            appendLog("[3012 xtool] Từ chối ghi .zip vì đích là symlink không hợp lệ.\n", runner: runner)
            buildStatusText = "Lỗi ghi file"
            return
        }
        do {
            try zipData.write(to: outURL, options: .atomic)
            appendLog("[3012 xtool] Đã tạo .github/workflows/build-xtool-ipa.yml và đóng gói tại packages/\(archiveName).\n", runner: runner)
            buildStatusText = "Đã xuất \(archiveName)"
            onWorkspaceChanged()
        } catch {
            appendLog("[3012 xtool] Không ghi được file .zip: \(error.localizedDescription)\n", runner: runner)
            buildStatusText = "Lỗi ghi file"
        }
    }

    // MARK: - On-Device .dylib Injector & Mach-O Patcher (LC_LOAD_DYLIB)
    @discardableResult
    public func injectDylibIntoIPA(
        ipaURL: URL,
        dylibURL: URL,
        workspaceRoot: URL,
        options: XtoolInjectionOptions = XtoolInjectionOptions(),
        runner: CodeRunnerService? = nil
    ) async -> URL? {
        guard !isInjecting else { return nil }
        isInjecting = true
        defer {
            isInjecting = false
            refreshLocalPackages(in: workspaceRoot)
        }

        buildLog += "[3012 Dylib Injector] Bắt đầu nhúng \(dylibURL.lastPathComponent) vào \(ipaURL.lastPathComponent)...\n"
        buildStatusText = "Đang giải nén .ipa..."
        runner?.consoleOutput = buildLog

        do {
            let progressHandler: @Sendable (String) -> Void = { [weak self, weak runner] msg in
                Task { @MainActor in
                    guard let self else { return }
                    self.buildLog += msg + "\n"
                    self.buildStatusText = msg
                    runner?.consoleOutput = self.buildLog
                }
            }
            let outputURL = try await Task.detached(priority: .userInitiated) {
                try Self.performOnDeviceDylibInjection(
                    ipaURL: ipaURL,
                    dylibURL: dylibURL,
                    workspaceRoot: workspaceRoot,
                    options: options,
                    onProgress: progressHandler
                )
            }.value
            buildLog += "[3012 Dylib Injector] Hoàn tất: packages/\(outputURL.lastPathComponent)\n"
            buildStatusText = "Đã nhúng: \(outputURL.lastPathComponent)"
            runner?.consoleOutput = buildLog
            return outputURL
        } catch {
            let errText = error.localizedDescription
            buildLog += "[3012 Dylib Injector] LỖI: \(errText)\n"
            buildStatusText = "Lỗi nhúng .dylib: \(errText)"
            runner?.consoleOutput = buildLog
            return nil
        }
    }

    private nonisolated static func performOnDeviceDylibInjection(
        ipaURL: URL,
        dylibURL: URL,
        workspaceRoot: URL,
        options: XtoolInjectionOptions,
        onProgress: @escaping @Sendable (String) -> Void
    ) throws -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: ipaURL.path) else {
            throw XtoolInjectionError.invalidIPA("Không tìm thấy file .ipa nguồn: \(ipaURL.lastPathComponent)")
        }
        guard fm.fileExists(atPath: dylibURL.path) else {
            throw XtoolInjectionError.dylibNotFound("Không tìm thấy file .dylib: \(dylibURL.lastPathComponent)")
        }

        let workRoot = fm.temporaryDirectory.appendingPathComponent("3012_ipainject_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workRoot) }

        try unzipIPAWithFallbackEncodings(from: ipaURL, to: workRoot)

        let canonWorkRoot = WorkspaceManager.canonicalPath(workRoot)
        let payloadDir = workRoot.appendingPathComponent("Payload", isDirectory: true)
        guard !isSymbolicLinkViaLstat(payloadDir),
              isContained(url: payloadDir, inside: canonWorkRoot),
              let payloadItems = try? fm.contentsOfDirectory(at: payloadDir, includingPropertiesForKeys: nil),
              let appBundleURL = payloadItems.first(where: { $0.pathExtension.lowercased() == "app" }),
              !isSymbolicLinkViaLstat(appBundleURL),
              isContained(url: appBundleURL, inside: canonWorkRoot) else {
            throw XtoolInjectionError.invalidIPA("Cấu trúc .ipa không hợp lệ hoặc chứa đường dẫn thoát sandbox (Payload/*.app).")
        }

        let plistURL = appBundleURL.appendingPathComponent("Info.plist")
        let canonBundle = WorkspaceManager.canonicalPath(appBundleURL)
        guard !isSymbolicLinkViaLstat(plistURL),
              isContained(url: plistURL, inside: canonWorkRoot),
              isContained(url: plistURL, inside: canonBundle),
              let plistData = readBoundedRegularFileData(at: plistURL, maxBytes: 4 * 1024 * 1024),
              var plistDict = try PropertyListSerialization.propertyList(from: plistData, options: .mutableContainersAndLeaves, format: nil) as? [String: Any],
              let execName = plistDict["CFBundleExecutable"] as? String,
              !execName.isEmpty,
              execName != ".",
              execName != "..",
              !execName.contains("/"),
              !execName.contains("\\") else {
            throw XtoolInjectionError.executableMissing("Không đọc được CFBundleExecutable hợp lệ trong Info.plist.")
        }

        let executableURL = appBundleURL.appendingPathComponent(execName)
        guard !isSymbolicLinkViaLstat(executableURL),
              isContained(url: executableURL, inside: canonWorkRoot),
              isContained(url: executableURL, inside: canonBundle),
              fm.fileExists(atPath: executableURL.path) else {
            throw XtoolInjectionError.executableMissing("Thiếu file thực thi chính '\(execName)' trong .app.")
        }

        if let dylibBytes = readBoundedRegularFileData(at: dylibURL, maxBytes: 64 * 1024 * 1024),
           dylibBytes.range(of: Data("CydiaSubstrate".utf8)) != nil
           || dylibBytes.range(of: Data("libsubstrate".utf8)) != nil {
            onProgress("• Lưu ý Non-JB: \(dylibURL.lastPathComponent) tham chiếu CydiaSubstrate/libsubstrate — hãy nhúng kèm libsubstrate/ElleKit hoặc dùng dylib thuần UIKit.")
        }

        // Update optional Info.plist overrides (Bundle ID / Display Name)
        var plistModified = false
        let cleanBundle = options.bundleIDOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanBundle.isEmpty {
            plistDict["CFBundleIdentifier"] = cleanBundle
            plistModified = true
        }
        let cleanDisplay = options.displayNameOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanDisplay.isEmpty {
            plistDict["CFBundleDisplayName"] = cleanDisplay
            plistDict["CFBundleName"] = cleanDisplay
            plistModified = true
        }
        if plistModified {
            guard isSafeNonSymlinkWriteTarget(plistURL) else {
                throw XtoolInjectionError.invalidIPA("Info.plist đích là symlink hoặc không phải tệp thường.")
            }
            let encodedPlist = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .binary, options: 0)
            try encodedPlist.write(to: plistURL, options: .atomic)
            onProgress("• Đã cập nhật Info.plist (BundleID / DisplayName)")
        }

        // Copy .dylib into Payload/<App>.app/Frameworks/
        let frameworksDir = appBundleURL.appendingPathComponent("Frameworks", isDirectory: true)
        guard !isSymbolicLinkViaLstat(frameworksDir),
              isContained(url: frameworksDir, inside: canonWorkRoot),
              isContained(url: frameworksDir, inside: canonBundle) else {
            throw XtoolInjectionError.invalidIPA("Thư mục Frameworks trong .ipa không hợp lệ.")
        }
        try fm.createDirectory(at: frameworksDir, withIntermediateDirectories: true)
        guard !isSymbolicLinkViaLstat(frameworksDir),
              isContained(url: frameworksDir, inside: canonWorkRoot) else {
            throw XtoolInjectionError.invalidIPA("Thư mục Frameworks thoát khỏi sandbox giải nén.")
        }
        let dylibFileName = dylibURL.lastPathComponent
        guard !dylibFileName.isEmpty,
              dylibFileName != ".",
              dylibFileName != "..",
              !dylibFileName.contains("/"),
              !dylibFileName.contains("\\") else {
            throw XtoolInjectionError.dylibNotFound("Tên file .dylib không hợp lệ.")
        }
        let destDylibURL = frameworksDir.appendingPathComponent(dylibFileName)
        guard !isSymbolicLinkViaLstat(destDylibURL),
              isContained(url: destDylibURL, inside: canonWorkRoot) else {
            throw XtoolInjectionError.invalidIPA("Đường dẫn đích .dylib không hợp lệ.")
        }
        if fm.fileExists(atPath: destDylibURL.path) {
            try fm.removeItem(at: destDylibURL)
        }
        var dylibStat = Darwin.stat()
        guard Darwin.lstat(dylibURL.path, &dylibStat) == 0,
              (UInt32(dylibStat.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
            throw XtoolInjectionError.dylibNotFound("Từ chối sao chép .dylib vì là symlink hoặc không phải tệp thường.")
        }
        try fm.copyItem(at: dylibURL, to: destDylibURL)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destDylibURL.path)

        let loadCommandPath = "@executable_path/Frameworks/\(dylibFileName)"
        onProgress("• Đã sao chép \(dylibFileName) vào Frameworks/")

        // Patch 64-bit Mach-O executable with LC_LOAD_DYLIB
        var binaryData = try readBoundedRegularFileDataThrowing(at: executableURL, maxBytes: 128 * 1024 * 1024)
        let patchStatus = try patchMachOLoadDylib(data: &binaryData, dylibInstallPath: loadCommandPath)
        switch patchStatus {
        case .inserted(let sliceCount, let path):
            guard isSafeNonSymlinkWriteTarget(executableURL) else {
                throw XtoolInjectionError.invalidMachO("File thực thi đích là symlink hoặc không phải tệp thường.")
            }
            try binaryData.write(to: executableURL, options: .atomic)
            onProgress("• Đã chèn LC_LOAD_DYLIB (\(sliceCount) slice) -> \(path)")
        case .alreadyPresent(let path):
            onProgress("• Binary đã chứa LC_LOAD_DYLIB -> \(path) (đã cập nhật .dylib)")
        }
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executableURL.path)

        if options.stripOldCodeSignature {
            let sigDir = appBundleURL.appendingPathComponent("_CodeSignature", isDirectory: true)
            guard !isSymbolicLinkViaLstat(sigDir),
                  isContained(url: sigDir, inside: canonWorkRoot),
                  isContained(url: sigDir, inside: canonBundle) else {
                throw XtoolInjectionError.invalidIPA("Thư mục _CodeSignature trong .ipa không hợp lệ.")
            }
            if fm.fileExists(atPath: sigDir.path) {
                try? fm.removeItem(at: sigDir)
                onProgress("• Đã xoá _CodeSignature cũ để sẵn sàng re-sign bằng .p12 / ESign / SideStore")
            }
        }

        let macOSXDir = workRoot.appendingPathComponent("__MACOSX", isDirectory: true)
        if !isSymbolicLinkViaLstat(macOSXDir),
           isContained(url: macOSXDir, inside: canonWorkRoot),
           fm.fileExists(atPath: macOSXDir.path) {
            try? fm.removeItem(at: macOSXDir)
        }

        let canonWorkspaceRoot = WorkspaceManager.canonicalPath(workspaceRoot)
        guard let packagesDir = prepareSafePackagesDirectory(in: workspaceRoot) else {
            throw XtoolInjectionError.packagingFailed("Thư mục packages/ chứa symlink hoặc thoát khỏi workspace.")
        }
        let baseAppName = ipaURL.deletingPathExtension().lastPathComponent
        let outputName = "\(baseAppName)-Injected.ipa"
        guard !outputName.contains("/"), !outputName.contains("\\"), !outputName.contains("\0") else {
            throw XtoolInjectionError.packagingFailed("Tên file .ipa đầu ra không hợp lệ.")
        }
        let outputURL = packagesDir.appendingPathComponent(outputName)
        let stagingZipURL = packagesDir.appendingPathComponent(".3012_ipa_stage_\(UUID().uuidString).ipa")
        guard isSafeTargetInDirectory(outputURL, canonicalRoot: canonWorkspaceRoot),
              isSafeTargetInDirectory(stagingZipURL, canonicalRoot: canonWorkspaceRoot) else {
            throw XtoolInjectionError.packagingFailed("Đường dẫn đích .ipa trong packages/ chứa symlink hoặc thoát khỏi workspace.")
        }
        var didCommitStagingZip = false
        defer {
            if !didCommitStagingZip {
                try? fm.removeItem(at: stagingZipURL)
            }
        }

        onProgress("• Đang đóng gói lại thành \(outputURL.lastPathComponent)...")
        do {
            try fm.zipItem(at: workRoot, to: stagingZipURL, shouldKeepParent: false)
            guard !isSymbolicLinkViaLstat(packagesDir),
                  isContained(url: packagesDir, inside: canonWorkspaceRoot),
                  isSafeTargetInDirectory(outputURL, canonicalRoot: canonWorkspaceRoot) else {
                throw XtoolInjectionError.packagingFailed("Đường dẫn đích .ipa trong packages/ đã thay đổi hoặc là symlink.")
            }
            if fm.fileExists(atPath: outputURL.path) {
                _ = try fm.replaceItemAt(outputURL, withItemAt: stagingZipURL)
            } else {
                try fm.moveItem(at: stagingZipURL, to: outputURL)
            }
            didCommitStagingZip = true
        } catch {
            throw XtoolInjectionError.packagingFailed("Không nén được file .ipa đầu ra: \(error.localizedDescription)")
        }
        return outputURL
    }

    // Pure Swift Mach-O 64-bit / Fat Universal Binary LC_LOAD_DYLIB Patcher
    public nonisolated static func patchMachOLoadDylib(
        data: inout Data,
        dylibInstallPath: String
    ) throws -> XtoolMachOPatchStatus {
        guard data.count >= 32 else {
            throw XtoolInjectionError.invalidMachO("File thực thi quá nhỏ, không phải Mach-O hợp lệ.")
        }

        let magicLE = readUInt32LE(data, at: 0)
        if magicLE == 0xfeedfacf { // MH_MAGIC_64
            let inserted = try patchSingleSlice64(data: &data, sliceOffset: 0, sliceLimit: data.count, dylibInstallPath: dylibInstallPath)
            return inserted ? .inserted(sliceCount: 1, loadPath: dylibInstallPath) : .alreadyPresent(loadPath: dylibInstallPath)
        }

        let magicBE = readUInt32BE(data, at: 0)
        if magicBE == 0xcafebabe { // FAT_MAGIC (Big-Endian header; 0xbebafeca when read LE)
            let archCount = Int(readUInt32BE(data, at: 4))
            let fatHeaderEnd = 8 + archCount * 20
            guard archCount > 0 && archCount <= 16, data.count >= fatHeaderEnd else {
                throw XtoolInjectionError.invalidMachO("Header Fat Binary không hợp lệ.")
            }
            var slices: [(offset: Int, end: Int)] = []
            slices.reserveCapacity(archCount)
            for idx in 0..<archCount {
                let archBase = 8 + idx * 20
                let sliceOffset = Int(readUInt32BE(data, at: archBase + 8))
                let sliceSize = Int(readUInt32BE(data, at: archBase + 12))
                guard sliceOffset >= fatHeaderEnd,
                      sliceSize >= 32,
                      sliceOffset <= data.count,
                      sliceSize <= data.count - sliceOffset else {
                    throw XtoolInjectionError.invalidMachO("Slice Fat Binary có offset/kích thước không hợp lệ hoặc chồng lên fat header.")
                }
                slices.append((offset: sliceOffset, end: sliceOffset + sliceSize))
            }
            let sortedSlices = slices.sorted { $0.offset < $1.offset }
            for idx in 1..<sortedSlices.count {
                guard sortedSlices[idx].offset >= sortedSlices[idx - 1].end else {
                    throw XtoolInjectionError.invalidMachO("Các slice trong Fat Binary bị chồng lấp nhau.")
                }
            }
            var patchedSlices = 0
            var alreadyHad = false
            for slice in slices {
                if readUInt32LE(data, at: slice.offset) == 0xfeedfacf {
                    let inserted = try patchSingleSlice64(
                        data: &data,
                        sliceOffset: slice.offset,
                        sliceLimit: slice.end,
                        dylibInstallPath: dylibInstallPath
                    )
                    if inserted {
                        patchedSlices += 1
                    } else {
                        alreadyHad = true
                    }
                }
            }
            if patchedSlices > 0 {
                return .inserted(sliceCount: patchedSlices, loadPath: dylibInstallPath)
            }
            if alreadyHad {
                return .alreadyPresent(loadPath: dylibInstallPath)
            }
            throw XtoolInjectionError.invalidMachO("Không tìm thấy slice 64-bit (arm64) trong Fat Binary.")
        }

        throw XtoolInjectionError.invalidMachO("Chỉ hỗ trợ Mach-O 64-bit (arm64 / arm64e).")
    }

    private nonisolated static func patchSingleSlice64(
        data: inout Data,
        sliceOffset: Int,
        sliceLimit: Int,
        dylibInstallPath: String
    ) throws -> Bool {
        let headerSize = 32 // sizeof(mach_header_64)
        guard sliceOffset + headerSize <= sliceLimit else {
            throw XtoolInjectionError.invalidMachO("Mach-O 64-bit header bị cắt cụt.")
        }

        let ncmds = Int(readUInt32LE(data, at: sliceOffset + 16))
        let sizeofcmds = Int(readUInt32LE(data, at: sliceOffset + 20))
        let commandsStart = sliceOffset + headerSize
        guard ncmds >= 0,
              sizeofcmds >= 0,
              sizeofcmds % 8 == 0,
              sizeofcmds <= sliceLimit - commandsStart,
              ncmds <= sizeofcmds / 8,
              ncmds < Int(UInt32.max) else {
            throw XtoolInjectionError.invalidMachO("Header Load Commands Mach-O không hợp lệ hoặc tràn giới hạn.")
        }
        let commandsEnd = commandsStart + sizeofcmds

        // Scan existing load commands for duplicate LC_LOAD_DYLIB or first section file offset
        var cursor = commandsStart
        var minSectionOffset = sliceLimit - sliceOffset
        for _ in 0..<ncmds {
            guard cursor + 8 <= commandsEnd else {
                throw XtoolInjectionError.invalidMachO("Bảng Load Commands Mach-O bị cắt cụt.")
            }
            let cmd = readUInt32LE(data, at: cursor)
            let cmdSize = Int(readUInt32LE(data, at: cursor + 4))
            guard cmdSize >= 8 && cursor + cmdSize <= commandsEnd else {
                throw XtoolInjectionError.invalidMachO("Kích thước Load Command Mach-O không hợp lệ (\(cmdSize)).")
            }

            // LC_ENCRYPTION_INFO (0x21) | LC_ENCRYPTION_INFO_64 (0x2c): reject FairPlay-encrypted binaries
            if (cmd == 0x00000021 || cmd == 0x0000002c), cmdSize >= 20 {
                let cryptID = readUInt32LE(data, at: cursor + 16)
                if cryptID != 0 {
                    throw XtoolInjectionError.invalidMachO("Binary đang bị mã hóa FairPlay (cryptid=\(cryptID)). Hãy dùng .ipa đã giải mã trước khi nhúng .dylib.")
                }
            }

            // LC_LOAD_DYLIB (0x0c) | LC_LOAD_WEAK_DYLIB (0x80000018) | LC_REEXPORT_DYLIB (0x8000001f)
            if (cmd == 0x0000000c || cmd == 0x80000018 || cmd == 0x8000001f), cmdSize >= 24 {
                let nameOffset = Int(readUInt32LE(data, at: cursor + 8))
                let strStart = cursor + nameOffset
                if strStart >= cursor + 24 && strStart < cursor + cmdSize {
                    let subStart = data.startIndex + strStart
                    let subEnd = data.startIndex + cursor + cmdSize
                    let sub = data[subStart..<subEnd]
                    let existingName = String(bytes: sub.prefix(while: { $0 != 0 }), encoding: .utf8) ?? ""
                    if existingName == dylibInstallPath {
                        return false
                    }
                }
            }

            // LC_SEGMENT_64 (0x19): find earliest non-zero section file offset inside __TEXT
            if cmd == 0x00000019, cmdSize >= 72 {
                let nsects = Int(readUInt32LE(data, at: cursor + 64))
                let maxSects = (cmdSize - 72) / 80
                var sectBase = cursor + 72
                for _ in 0..<min(max(0, nsects), maxSects) {
                    guard sectBase + 80 <= cursor + cmdSize else { break }
                    let sectOffset = Int(readUInt32LE(data, at: sectBase + 48))
                    if sectOffset > 0 && sectOffset < minSectionOffset {
                        minSectionOffset = sectOffset
                    }
                    sectBase += 80
                }
            }

            cursor += cmdSize
        }

        let pathBytes = Array(dylibInstallPath.utf8)
        let unalignedSize = 24 + pathBytes.count + 1
        let newCmdSize = (unalignedSize + 7) & ~7

        guard newCmdSize <= Int(UInt32.max) - sizeofcmds else {
            throw XtoolInjectionError.invalidMachO("Tổng kích thước Load Commands Mach-O vượt giới hạn UInt32.")
        }

        let firstCodeFilePos = sliceOffset + minSectionOffset
        let availablePadding = firstCodeFilePos - commandsEnd
        guard availablePadding >= newCmdSize, newCmdSize <= sliceLimit - commandsEnd else {
            throw XtoolInjectionError.insufficientHeaderPadding(
                available: max(0, availablePadding),
                required: newCmdSize
            )
        }
        let padStart = data.startIndex + commandsEnd
        let padEnd = data.startIndex + commandsEnd + newCmdSize
        if data[padStart..<padEnd].contains(where: { $0 != 0 }) {
            throw XtoolInjectionError.insufficientHeaderPadding(
                available: 0,
                required: newCmdSize
            )
        }

        var loadCmd = Data(count: newCmdSize)
        writeUInt32LE(0x0000000c, to: &loadCmd, at: 0)          // LC_LOAD_DYLIB
        writeUInt32LE(UInt32(newCmdSize), to: &loadCmd, at: 4)  // cmdsize (8-byte aligned)
        writeUInt32LE(24, to: &loadCmd, at: 8)                  // dylib.name.offset
        writeUInt32LE(2, to: &loadCmd, at: 12)                  // timestamp
        writeUInt32LE(0x00010000, to: &loadCmd, at: 16)         // current_version 1.0.0
        writeUInt32LE(0x00010000, to: &loadCmd, at: 20)         // compatibility_version 1.0.0
        loadCmd.replaceSubrange(24..<(24 + pathBytes.count), with: pathBytes)

        data.replaceSubrange(padStart..<padEnd, with: loadCmd)
        writeUInt32LE(UInt32(ncmds + 1), to: &data, at: sliceOffset + 16)
        writeUInt32LE(UInt32(sizeofcmds + newCmdSize), to: &data, at: sliceOffset + 20)
        return true
    }

    private nonisolated static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        guard offset >= 0, base + 4 <= data.endIndex else { return 0 }
        let b0 = UInt32(data[base])
        let b1 = UInt32(data[base + 1]) << 8
        let b2 = UInt32(data[base + 2]) << 16
        let b3 = UInt32(data[base + 3]) << 24
        return b0 | b1 | b2 | b3
    }

    private nonisolated static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        guard offset >= 0, base + 4 <= data.endIndex else { return 0 }
        let b0 = UInt32(data[base]) << 24
        let b1 = UInt32(data[base + 1]) << 16
        let b2 = UInt32(data[base + 2]) << 8
        let b3 = UInt32(data[base + 3])
        return b0 | b1 | b2 | b3
    }

    private nonisolated static func writeUInt32LE(_ value: UInt32, to data: inout Data, at offset: Int) {
        let base = data.startIndex + offset
        guard offset >= 0, base + 4 <= data.endIndex else { return }
        data[base] = UInt8(value & 0xff)
        data[base + 1] = UInt8((value >> 8) & 0xff)
        data[base + 2] = UInt8((value >> 16) & 0xff)
        data[base + 3] = UInt8((value >> 24) & 0xff)
    }

    private nonisolated static func isSymbolicLinkViaLstat(_ url: URL) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(url.path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFLNK)
    }

    private nonisolated static func isNonSymlinkDirectory(_ url: URL) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(url.path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR)
    }

    private nonisolated static func readBoundedRegularFileData(at url: URL, maxBytes: Int) -> Data? {
        try? readBoundedRegularFileDataThrowing(at: url, maxBytes: maxBytes)
    }

    private nonisolated static func readBoundedRegularFileDataThrowing(at url: URL, maxBytes: Int) throws -> Data {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            throw XtoolInjectionError.invalidIPA("Không thể mở tệp thường an toàn: \(url.lastPathComponent)")
        }
        defer { _ = Darwin.close(fd) }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
              st.st_size >= 0 else {
            throw XtoolInjectionError.invalidIPA("Từ chối đọc tệp không phải tệp thường: \(url.lastPathComponent)")
        }
        guard st.st_size <= Int64(maxBytes) else {
            throw XtoolInjectionError.invalidIPA("Tệp vượt quá giới hạn kích thước (\(maxBytes / (1024 * 1024)) MiB): \(url.lastPathComponent)")
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else {
            throw XtoolInjectionError.invalidIPA("Tệp vượt quá giới hạn kích thước (\(maxBytes / (1024 * 1024)) MiB): \(url.lastPathComponent)")
        }
        return data
    }

    private nonisolated static func readBoundedRegularUTF8String(at url: URL, maxBytes: Int = 4 * 1024 * 1024) -> String? {
        guard let data = readBoundedRegularFileData(at: url, maxBytes: maxBytes) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private nonisolated static func isSafeNonSymlinkWriteTarget(_ url: URL) -> Bool {
        var st = Darwin.stat()
        if Darwin.lstat(url.path, &st) == 0 {
            return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG)
        }
        return errno == ENOENT
    }

    private nonisolated static func isContained(url: URL, inside canonicalRoot: String) -> Bool {
        let rootPrefix = canonicalRoot == "/" ? "/" : canonicalRoot + "/"
        let canon = WorkspaceManager.canonicalPath(url)
        return canon.hasPrefix(rootPrefix)
    }

    private nonisolated static func prepareSafePackagesDirectory(in workspaceRoot: URL) -> URL? {
        let canonRoot = WorkspaceManager.canonicalPath(workspaceRoot)
        let packagesDir = workspaceRoot.appendingPathComponent("packages", isDirectory: true)
        let fm = FileManager.default
        var st = Darwin.stat()
        if Darwin.lstat(packagesDir.path, &st) == 0 {
            guard (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR) else {
                return nil
            }
        } else if errno == ENOENT {
            do {
                try fm.createDirectory(at: packagesDir, withIntermediateDirectories: false)
            } catch {
                return nil
            }
            var postSt = Darwin.stat()
            guard Darwin.lstat(packagesDir.path, &postSt) == 0,
                  (UInt32(postSt.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR) else {
                return nil
            }
        } else {
            return nil
        }
        guard isContained(url: packagesDir, inside: canonRoot) else {
            return nil
        }
        return packagesDir
    }

    private nonisolated static func isSafeTargetInDirectory(
        _ url: URL,
        canonicalRoot: String
    ) -> Bool {
        isSafeNonSymlinkWriteTarget(url) && isContained(url: url, inside: canonicalRoot)
    }

    private nonisolated static func isSafeSinglePathComponent(_ name: String) -> Bool {
        guard !name.isEmpty,
              name != ".",
              name != "..",
              !name.contains("/"),
              !name.contains("\\"),
              !name.contains("\0") else {
            return false
        }
        return true
    }

    private nonisolated static func prepareSafeWorkspaceWriteTarget(
        workspaceRoot: URL,
        relativeDirectories: [String],
        fileName: String
    ) -> URL? {
        guard isSafeSinglePathComponent(fileName) else { return nil }
        let canonRoot = WorkspaceManager.canonicalPath(workspaceRoot)
        let fm = FileManager.default
        var currentDir = workspaceRoot
        for comp in relativeDirectories {
            guard isSafeSinglePathComponent(comp) else { return nil }
            currentDir = currentDir.appendingPathComponent(comp, isDirectory: true)
            var st = Darwin.stat()
            if Darwin.lstat(currentDir.path, &st) == 0 {
                guard (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR) else {
                    return nil
                }
            } else if errno == ENOENT {
                do {
                    try fm.createDirectory(at: currentDir, withIntermediateDirectories: false)
                } catch {
                    return nil
                }
                var postSt = Darwin.stat()
                guard Darwin.lstat(currentDir.path, &postSt) == 0,
                      (UInt32(postSt.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR) else {
                    return nil
                }
            } else {
                return nil
            }
            guard isContained(url: currentDir, inside: canonRoot) else {
                return nil
            }
        }
        let targetURL = currentDir.appendingPathComponent(fileName)
        guard isSafeNonSymlinkWriteTarget(targetURL),
              isContained(url: targetURL, inside: canonRoot) else {
            return nil
        }
        return targetURL
    }

    private nonisolated static func isSensitiveXtoolPackagingPath(
        relPath: String,
        itemName: String,
        isDirectory: Bool
    ) -> Bool {
        let lowerName = itemName.lowercased()
        if lowerName == ".ssh" || lowerName == ".aws" {
            return true
        }
        if isDirectory {
            return AgentContextSecretGuard.isSensitivePath(relPath)
        }
        if lowerName == ".env" || lowerName.hasPrefix(".env.") {
            return true
        }
        let ext = (itemName as NSString).pathExtension.lowercased()
        let sensitiveExts: Set<String> = [
            "p12", "pfx", "pem", "key", "p8", "mobileprovision", "provisionprofile"
        ]
        if sensitiveExts.contains(ext) {
            return true
        }
        return AgentContextSecretGuard.isSensitivePath(relPath)
    }

    private nonisolated static func unzipIPAWithFallbackEncodings(from archiveURL: URL, to destinationURL: URL) throws {
        try SafeZipExtractor.extract(
            from: archiveURL,
            to: destinationURL,
            maxEntries: 15_000,
            maxTotalUncompressedBytes: 512 * 1024 * 1024,
            maxSingleFileBytes: 256 * 1024 * 1024
        )
    }

    // MARK: - Helpers & Templates
    private func appendLog(_ text: String, runner: CodeRunnerService?) {
        buildLog += text
        if buildLog.count > 120_000 {
            buildLog = String(buildLog.suffix(100_000))
        }
        runner?.consoleOutput = buildLog
    }

    private func syncOpenTab(in workspace: WorkspaceManager, fileURL: URL, content: String) {
        let targetCanon = WorkspaceManager.canonicalPath(fileURL)
        if let tabIdx = workspace.openTabs.firstIndex(where: { WorkspaceManager.canonicalPath($0.fileURL) == targetCanon }) {
            workspace.openTabs[tabIdx].content = content
            workspace.openTabs[tabIdx].savedContent = content
        }
    }

    nonisolated private static func createCleanXtoolZipData(workspaceRoot: URL) -> Data? {
        let fm = FileManager.default
        let maxTotalZipBytes: Int64 = 128 * 1024 * 1024
        var stagedBytes: Int64 = 0
        let stageID = UUID().uuidString
        let stageParent = fm.temporaryDirectory.appendingPathComponent("3012_xstage_\(stageID)", isDirectory: true)
        let projectStage = stageParent.appendingPathComponent(workspaceRoot.lastPathComponent, isDirectory: true)
        let destZip = fm.temporaryDirectory.appendingPathComponent("3012_xtool_\(stageID).zip")

        defer {
            try? fm.removeItem(at: stageParent)
            try? fm.removeItem(at: destZip)
        }

        do {
            try fm.createDirectory(at: projectStage, withIntermediateDirectories: true)
            let excludedDirs: Set<String> = [
                ".git", ".build", ".swiftpm", "packages", "xtool", ".xtool-tmp",
                "node_modules", "__MACOSX", ".ssh", ".aws"
            ]
            let canonicalRoot = WorkspaceManager.canonicalPath(workspaceRoot)
            let rootPrefix = canonicalRoot == "/" ? "/" : canonicalRoot + "/"
            if let enumerator = fm.enumerator(
                at: workspaceRoot,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: []
            ) {
                for case let url as URL in enumerator {
                    if isSymbolicLinkViaLstat(url) {
                        continue
                    }
                    let isDir = isNonSymlinkDirectory(url)
                    let name = url.lastPathComponent
                    if excludedDirs.contains(name) || name.hasPrefix(".3012") || name == ".DS_Store" {
                        if isDir { enumerator.skipDescendants() }
                        continue
                    }
                    let canonicalItem = WorkspaceManager.canonicalPath(url)
                    guard canonicalItem.hasPrefix(rootPrefix) else {
                        if isDir { enumerator.skipDescendants() }
                        continue
                    }
                    let rel = String(canonicalItem.dropFirst(rootPrefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    guard !rel.isEmpty else { continue }
                    if isSensitiveXtoolPackagingPath(relPath: rel, itemName: name, isDirectory: isDir) {
                        if isDir { enumerator.skipDescendants() }
                        continue
                    }
                    let targetURL = projectStage.appendingPathComponent(rel)
                    if isDir {
                        try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
                    } else {
                        var itemStat = Darwin.stat()
                        guard Darwin.lstat(url.path, &itemStat) == 0,
                              (UInt32(itemStat.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
                              itemStat.st_size >= 0 else {
                            continue
                        }
                        guard itemStat.st_size <= maxTotalZipBytes - stagedBytes else {
                            return nil
                        }
                        stagedBytes += itemStat.st_size
                        try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try fm.copyItem(at: url, to: targetURL)
                    }
                }
            }

            try fm.zipItem(at: projectStage, to: destZip, shouldKeepParent: true)
            return readBoundedRegularFileData(at: destZip, maxBytes: Int(maxTotalZipBytes))
        } catch {
            return nil
        }
    }

    private static func yamlScalarValue(forKey key: String, in trimmedLine: String) -> String? {
        guard trimmedLine.hasPrefix("\(key):") else { return nil }
        var val = String(trimmedLine.dropFirst(key.count + 1))
        if let hashRange = val.range(of: " #") {
            val = String(val[..<hashRange.lowerBound])
        }
        return val
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    }

    private static func extractSwiftPackageName(from packageSwift: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"name\s*:\s*"([^"]+)""#),
              let match = regex.firstMatch(in: packageSwift, range: NSRange(location: 0, length: (packageSwift as NSString).length)),
              match.numberOfRanges >= 2 else { return nil }
        return (packageSwift as NSString).substring(with: match.range(at: 1))
    }

    private static func extractSwiftPackageLibraryNames(from packageSwift: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"\.library\s*\(\s*name\s*:\s*"([^"]+)""#) else {
            return []
        }
        let ns = packageSwift as NSString
        return regex.matches(in: packageSwift, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard m.numberOfRanges >= 2 else { return nil }
            return ns.substring(with: m.range(at: 1))
        }
    }

    public static func sanitizeSwiftIdentifier(_ raw: String, fallback: String) -> String {
        let allowed = raw.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == "_"
        }
        var out = String(String.UnicodeScalarView(allowed))
        if let first = out.first, first.isNumber {
            out = "X" + out
        }
        return out.isEmpty ? fallback : out
    }

    private static func standardAppInfoPlist(displayName: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \t<key>CFBundleDisplayName</key>
        \t<string>\(displayName)</string>
        \t<key>UILaunchScreen</key>
        \t<dict/>
        </dict>
        </plist>
        """
    }

    private static func widgetExtensionInfoPlist(extensionName: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \t<key>CFBundleDisplayName</key>
        \t<string>\(extensionName)</string>
        \t<key>NSExtension</key>
        \t<dict>
        \t\t<key>NSExtensionPointIdentifier</key>
        \t\t<string>com.apple.widgetkit-extension</string>
        \t</dict>
        </dict>
        </plist>
        """
    }

    private static func githubWorkflowTemplate(productName: String) -> String {
        let safeProduct = Self.sanitizeSwiftIdentifier(productName, fallback: "App3012")
        return """
        name: Build xtool Unsigned IPA

        on:
          workflow_dispatch:
          push:

        jobs:
          build-xtool:
            runs-on: macos-14
            steps:
              - uses: actions/checkout@v4
              - name: Package SwiftPM via xtool
                run: |
                  brew install xtool-org/tap/xtool || true
                  if command -v xtool >/dev/null 2>&1; then
                    xtool dev build
                  else
                    swift build -c release
                    BIN=$(find .build/release -maxdepth 1 -type f -perm +111 | head -n 1 || true)
                    if [ -n "$BIN" ]; then
                      mkdir -p "Payload/\(safeProduct).app"
                      cp "$BIN" "Payload/\(safeProduct).app/\(safeProduct)"
                      [ -f Info.plist ] && cp Info.plist "Payload/\(safeProduct).app/Info.plist"
                      zip -qr "\(safeProduct)-Unsigned.ipa" Payload
                    fi
                  fi
              - uses: actions/upload-artifact@v4
                if: always()
                with:
                  name: \(safeProduct)-xtool-output
                  path: |
                    xtool/**/*.ipa
                    *.ipa
                    .build/release/**
        """
    }
}
