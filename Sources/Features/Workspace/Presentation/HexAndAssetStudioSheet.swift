import Darwin
import Foundation
import SwiftUI
import UIKit
import WebKit

// MARK: - #14 Hex Dump & Image / SVG Asset Studio Sheet

public struct HexAndAssetStudioSheet: View {
    @Environment(\.appInteractions) var appInteractions
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var preferences: EditorPreferences
    public let initialRelativePath: String?

    private enum FileFilter: Int, CaseIterable {
        case all = 0
        case assets = 1
        case binary = 2
    }

    @State private var allFiles: [String] = []
    @State private var capturedWorkspaceRoot: String = ""
    @State private var filter: FileFilter = .all
    @State private var selectedRelativePath: String = ""
    @State private var loadedData: Data = Data()
    @State private var totalFileBytes: Int = 0
    @State private var cachedMagicSignature: String = "Empty"
    @State private var cachedPrintablePercent: Int = 0
    @State private var pageOffset = 0
    @State private var jumpOffset = ""
    @State private var pageRequest = UUID()
    @State private var showDecoder = false
    @State private var hexRows: [HexDumpRow] = []
    @State private var hexTruncated: Bool = false
    @State private var hexQuery: String = ""
    @State private var loadedImage: UIImage? = nil
    @State private var cachedJPEGBytes: Int? = nil
    @State private var isEstimatingJPEG: Bool = false
    @State private var isExportingAsset: Bool = false
    @State private var jpegEstimateTask: Task<Void, Never>? = nil
    @State private var assetExportTask: Task<Void, Never>? = nil
    @State private var svgMarkup: String = ""
    @State private var imageZoom: CGFloat = 1.0
    @State private var baseImageZoom: CGFloat = 1.0
    @State private var jpegQuality: Double = 0.82
    @State private var forceHexMode: Bool = false
    @State private var statusBanner: String? = nil
    @State private var errorBanner: String? = nil
    @StateObject private var svgSnapshotBox = SVGWebViewSnapshotBox()

    public init(
        workspace: WorkspaceManager,
        preferences: EditorPreferences,
        initialRelativePath: String? = nil
    ) {
        self.workspace = workspace
        self.preferences = preferences
        self.initialRelativePath = initialRelativePath
    }

    private var filteredFiles: [String] {
        switch filter {
        case .all:
            return allFiles
        case .assets:
            return allFiles.filter { path in
                let ext = (path as NSString).pathExtension.lowercased()
                return InspectorFileSecurity.rasterImageExtensions.contains(ext) || ext == "svg"
            }
        case .binary:
            return allFiles.filter { path in
                let ext = (path as NSString).pathExtension.lowercased()
                return InspectorFileSecurity.binaryExtensions.contains(ext)
            }
        }
    }

    private var selectedExtension: String {
        (selectedRelativePath as NSString).pathExtension.lowercased()
    }

    private var isRasterImage: Bool {
        InspectorFileSecurity.rasterImageExtensions.contains(selectedExtension) && loadedImage != nil
    }

    private var isSVGAsset: Bool {
        selectedExtension == "svg" && !svgMarkup.isEmpty
    }

    private var filteredHexRows: [HexDumpRow] {
        let q = hexQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return hexRows }
        return hexRows.filter { row in
            row.offsetHex.lowercased().contains(q)
                || row.hexBytes.lowercased().contains(q)
                || row.asciiPreview.lowercased().contains(q)
        }
    }

    public var body: some View {
        let palette = preferences.activePalette

        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                assetTopBar

                if let banner = statusBanner {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                            .font(.system(size: 12))
                        Text(banner)
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(2)
                        Spacer()
                        Button { statusBanner = nil } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.green.opacity(0.12))
                }

                if let err = errorBanner {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.red)
                            .font(.system(size: 12))
                        Text(err)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.red)
                            .lineLimit(2)
                        Spacer()
                        Button { errorBanner = nil } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.red.opacity(0.12))
                }

                Divider()

                if selectedRelativePath.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "photo")
                            .font(.system(size: 36))
                            .foregroundColor(.secondary)
                        Text(preferences.tr("Chọn file ảnh, SVG hoặc nhị phân để kiểm tra.", "Select any image, SVG, or binary file to inspect."))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(24)
                } else if isRasterImage && !forceHexMode, let image = loadedImage {
                    rasterImageInspector(image: image)
                } else if isSVGAsset && !forceHexMode {
                    svgInspector(palette: palette)
                } else {
                    hexDumpInspector(palette: palette)
                }
            }
            .navigationTitle(preferences.tr("Hex & Asset Studio", "Hex & Asset Studio"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                bootstrapAssetStudio()
            }
            .onDisappear {
                jpegEstimateTask?.cancel()
                jpegEstimateTask = nil
                assetExportTask?.cancel()
                assetExportTask = nil
            }
        }
    }

    private var assetTopBar: some View {
        VStack(spacing: 8) {
            IDESectionTabs(selection: $filter, items: [
                (FileFilter.all, "square.grid.2x2", preferences.tr("Tất cả", "All")),
                (FileFilter.assets, "photo", preferences.tr("Ảnh / SVG", "Images / SVG")),
                (FileFilter.binary, "doc", preferences.tr("Nhị phân", "Binary"))
            ])

            HStack(spacing: 8) {
                Menu {
                    if filteredFiles.isEmpty {
                        Text(preferences.tr("Không có file phù hợp", "No matching files"))
                    } else {
                        ForEach(filteredFiles.prefix(100), id: \.self) { path in
                            Button(path) {
                                loadFile(relativePath: path)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: (isRasterImage || isSVGAsset) ? "photo" : "doc.text")
                            .foregroundColor(.accentColor)
                        Text(selectedRelativePath.isEmpty
                             ? preferences.tr("Chọn file trong workspace...", "Pick workspace file...")
                             : selectedRelativePath)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(8)
                }

                Spacer()

                if isRasterImage || isSVGAsset {
                    IDEPillButton(prominence: .secondary, tint: .purple) {
                        forceHexMode.toggle()
                    } label: {
                        Text(forceHexMode ? preferences.tr("Xem Ảnh", "Preview") : "Hex")
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    @ViewBuilder
    private func rasterImageInspector(image: UIImage) -> some View {
        let pixelW = Int(image.size.width * image.scale)
        let pixelH = Int(image.size.height * image.scale)
        let jpegBytes = cachedJPEGBytes ?? 0

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    statBadge(title: preferences.tr("Độ phân giải", "Resolution"), value: "\(pixelW) × \(pixelH) px")
                    statBadge(title: preferences.tr("Dung lượng", "File Size"), value: InspectorFileSecurity.humanReadableByteCount(totalFileBytes))
                    statBadge(title: preferences.tr("Định dạng", "Format"), value: selectedExtension.uppercased())
                }

                HStack(spacing: 8) {
                    Button {
                        imageZoom = max(0.5, imageZoom - 0.25)
                        baseImageZoom = imageZoom
                    } label: {
                        Image(systemName: "minus.magnifyingglass")
                    }
                    .buttonStyle(.bordered)

                    Text("\(Int(round(imageZoom * 100)))%")
                        .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                        .frame(minWidth: 44)

                    Button {
                        imageZoom = min(4.0, imageZoom + 0.25)
                        baseImageZoom = imageZoom
                    } label: {
                        Image(systemName: "plus.magnifyingglass")
                    }
                    .buttonStyle(.bordered)

                    Button("100%") {
                        imageZoom = 1.0
                        baseImageZoom = 1.0
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    IDEPillButton(prominence: .secondary, tint: .accentColor) {
                        UIPasteboard.general.image = image
                        statusBanner = preferences.tr("Đã chép ảnh vào Clipboard.", "Copied image to Clipboard.")
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.on.doc")
                            Text(preferences.tr("Chép", "Copy"))
                        }
                    }
                }

                ScrollView([.horizontal, .vertical]) {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(
                            width: max(220, min(image.size.width, 360)) * imageZoom,
                            height: max(180, min(image.size.height, 300)) * imageZoom
                        )
                        .padding(12)
                }
                .frame(height: 280)
                .frame(maxWidth: .infinity)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)
                .gesture(
                    MagnificationGesture()
                        .onChanged { scale in
                            imageZoom = max(0.5, min(4.0, baseImageZoom * scale))
                        }
                        .onEnded { _ in
                            baseImageZoom = imageZoom
                        }
                )

                VStack(alignment: .leading, spacing: 10) {
                    Text(preferences.tr("Xuất lại & Nén Ảnh", "Re-Export & Compress"))
                        .font(.system(size: 13, weight: .bold))

                    HStack {
                        Text(preferences.tr("Chất lượng JPEG: \(Int(round(jpegQuality * 100)))%", "JPEG Quality: {0}%", values: ["\(Int(round(jpegQuality * 100)))"]))
                            .font(.system(size: 11.5, design: .monospaced))
                        Spacer()
                        if isEstimatingJPEG {
                            ProgressView()
                                .scaleEffect(0.65)
                        } else {
                            Text("≈ \(InspectorFileSecurity.humanReadableByteCount(jpegBytes))")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }

                    Slider(value: $jpegQuality, in: 0.30...0.95, step: 0.05)
                        .onChange(of: jpegQuality) { _ in
                            recomputeJPEGByteEstimate(debounced: true)
                        }

                    HStack(spacing: 10) {
                        IDEActionButton(prominence: .prominent, tint: .accentColor, compact: true) {
                            exportRasterImage(image: image, asJPEG: true)
                        } label: {
                            Label(preferences.tr("Xuất JPEG nén", "Export Compressed JPEG"), systemImage: "square.and.arrow.down")
                        }
                        .disabled(isExportingAsset)

                        IDEActionButton(prominence: .secondary, tint: .green, compact: true) {
                            exportRasterImage(image: image, asJPEG: false)
                        } label: {
                            Label(preferences.tr("Xuất PNG", "Export PNG"), systemImage: "square.and.arrow.down")
                        }
                        .disabled(isExportingAsset)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func svgInspector(palette: IDEColorPalette) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    statBadge(title: preferences.tr("Định dạng", "Format"), value: "SVG Vector")
                    statBadge(title: preferences.tr("Dung lượng", "File Size"), value: InspectorFileSecurity.humanReadableByteCount(totalFileBytes))
                    statBadge(title: L10n.tr("Môi trường JS cách ly", "JS Sandbox"), value: "OFF")
                }

                SandboxedSVGPreviewView(
                    svgMarkup: svgMarkup,
                    isDark: palette.isDark,
                    snapshotBox: svgSnapshotBox
                )
                .frame(height: 260)
                .cornerRadius(12)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                )

                HStack(spacing: 10) {
                    IDEActionButton(prominence: .prominent, tint: .accentColor, compact: true) {
                        rasterizeSVGToPNG()
                    } label: {
                        Label(preferences.tr("Kết xuất SVG → PNG", "Rasterize SVG → PNG"), systemImage: "photo")
                    }
                    .disabled(isExportingAsset)

                    IDEActionButton(prominence: .secondary, tint: .purple, compact: true) {
                        UIPasteboard.general.string = svgMarkup
                        statusBanner = preferences.tr("Đã chép mã nguồn SVG.", "Copied SVG source.")
                    } label: {
                        Label(preferences.tr("Chép SVG", "Copy SVG"), systemImage: "doc.on.doc")
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(preferences.tr("Mã nguồn SVG (rút gọn)", "SVG Source Preview"))
                        .font(.system(size: 12, weight: .bold))
                    ScrollView {
                        Text(String(svgMarkup.prefix(4000)))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(Color(hex: palette.foreground))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 160)
                    .background(Color(hex: palette.editorBackground))
                    .cornerRadius(8)
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func hexDumpInspector(palette: IDEColorPalette) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    statBadge(title: preferences.tr("Kích thước", "Size"), value: InspectorFileSecurity.humanReadableByteCount(totalFileBytes))
                    statBadge(title: L10n.tr("Thông minh", "Magic"), value: cachedMagicSignature)
                    statBadge(title: "ASCII", value: "\(cachedPrintablePercent)%")
                }

                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.secondary)
                            .font(.system(size: 12))
                        TextField(preferences.tr("Lọc offset (00000010), hex (4d 5a) hoặc ASCII...", "Filter offset (00000010), hex (4d 5a) or ASCII..."), text: $hexQuery)
                            .font(.system(size: 12, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        if !hexQuery.isEmpty {
                            Button { hexQuery = "" } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(8)

                    IDEPillButton(prominence: .secondary, tint: .accentColor) {
                        let dump = filteredHexRows.prefix(256).map(\.formattedLine).joined(separator: "\n")
                        UIPasteboard.general.string = dump
                        statusBanner = preferences.tr("Đã chép \(min(filteredHexRows.count, 256)) dòng Hex.", "Copied {0} hex rows.", values: ["\(min(filteredHexRows.count, 256))"])
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.on.doc")
                            Text(L10n.tr("Sao chép", "Copy"))
                        }
                    }
                }

                HStack {
                    Button { readPage(max(0, pageOffset - 16384)) } label: {
                        Image(systemName: "chevron.left").frame(width: 36, height: 40)
                    }.disabled(pageOffset == 0)
                    TextField(String(format: "0x%08llX", pageOffset), text: $jumpOffset)
                        .font(.system(.footnote, design: .monospaced))
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .onSubmit { jumpToHex() }
                    Button("Go") { jumpToHex() }.disabled(jumpOffset.isEmpty)
                    Button { readPage(pageOffset + 16384) } label: {
                        Image(systemName: "chevron.right").frame(width: 36, height: 40)
                    }.disabled(pageOffset + 16384 >= totalFileBytes)
                    Button("Hex ⇄ UTF-8") { showDecoder = true }.font(.caption)
                }
                .sheet(isPresented: $showDecoder) { ByteConverter() }
                if hexTruncated {
                    Text("\(pageOffset + 1) – \(min(pageOffset + 16384, totalFileBytes)) / \(totalFileBytes) B")
                        .font(.caption.monospacedDigit()).foregroundColor(.secondary)
                }
            }
            .padding(12)
            .background(Color(uiColor: .secondarySystemGroupedBackground))

            Divider()

            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(filteredHexRows) { row in
                        HStack(spacing: 10) {
                            Text(row.offsetHex)
                                .foregroundColor(Color(hex: palette.accent))
                            Text(row.hexBytes)
                                .foregroundColor(Color(hex: palette.foreground))
                            Text("|\(row.asciiPreview)|")
                                .foregroundColor(Color(hex: palette.string))
                        }
                        .font(.system(size: 11, design: .monospaced))
                    }
                }
                .padding(10)
            }
            .id(pageOffset)
            .background(Color(hex: palette.editorBackground))
        }
    }

    private func jumpToHex() {
        var input = jumpOffset.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if input.hasPrefix("0x") { input.removeFirst(2) }
        guard let offset = Int(input, radix: 16), offset >= 0, offset < totalFileBytes else {
            errorBanner = preferences.tr("Offset ngoài phạm vi", "Offset out of range")
            return
        }
        readPage(offset)
    }

    private func readPage(_ offset: Int) {
        guard offset >= 0, offset < totalFileBytes,
              capturedWorkspaceRoot == WorkspaceManager.canonicalPath(workspace.rootURL),
              let file = InspectorFileSecurity.resolveExistingSafeFile(relativePath: selectedRelativePath, workspace: workspace) else { return }
        let id = UUID(), url = file.url
        pageRequest = id
        Task { @MainActor in
            let rows = await Task.detached(priority: .userInitiated) { () -> [HexDumpRow]? in
                guard let opened = GitService.openRegularFileDescriptor(url) else { return nil }
                let handle = FileHandle(fileDescriptor: opened.fd, closeOnDealloc: true)
                defer { try? handle.close() }
                do {
                    try handle.seek(toOffset: UInt64(offset))
                    guard let data = try handle.read(upToCount: 16384), !data.isEmpty else { return nil }
                    return HexDumpCore.format(data: data).rows.map { row in
                        HexDumpRow(id: offset + row.id, offsetHex: String(format: "%08llx", offset + row.id),
                                   hexBytes: row.hexBytes, asciiPreview: row.asciiPreview)
                    }
                } catch { return nil }
            }.value
            guard pageRequest == id, capturedWorkspaceRoot == WorkspaceManager.canonicalPath(workspace.rootURL) else { return }
            guard let rows else { errorBanner = preferences.tr("Không đọc được tệp", "Cannot read file"); return }
            hexRows = rows
            pageOffset = offset
            jumpOffset = ""
            hexQuery = ""
            errorBanner = nil
        }
    }

    private func statBadge(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .tertiarySystemGroupedBackground))
        .cornerRadius(8)
    }

    private func bootstrapAssetStudio() {
        capturedWorkspaceRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        allFiles = InspectorFileSecurity.listSafeWorkspaceFiles(workspace: workspace, includeBinaries: true)
        if let initial = initialRelativePath,
           !initial.isEmpty {
            loadFile(relativePath: initial)
            return
        }
        if let active = workspace.activeTab,
           let rel = workspace.relativePathIfInsideRoot(active.fileURL),
           allFiles.contains(rel) {
            loadFile(relativePath: rel)
        } else if let first = allFiles.first {
            loadFile(relativePath: first)
        }
    }

    private func loadFile(relativePath: String) {
        guard let resolved = InspectorFileSecurity.resolveExistingSafeFile(relativePath: relativePath, workspace: workspace) else {
            errorBanner = preferences.tr("Không thể mở file (ngoài workspace hoặc file nhạy cảm).", "Blocked: file is outside workspace root or sensitive.")
            return
        }

        let ext = resolved.url.pathExtension.lowercased()
        let readCap = (InspectorFileSecurity.rasterImageExtensions.contains(ext) || ext == "svg")
            ? (12 * 1024 * 1024)
            : (64 * 1024)

        guard let read = InspectorFileSecurity.readBoundedData(at: resolved.url, maxBytes: readCap) else {
            errorBanner = preferences.tr("Không thể đọc dữ liệu file \(resolved.relativePath).", "Could not read file data for {0}.", values: ["\(resolved.relativePath)"])
            return
        }

        capturedWorkspaceRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        selectedRelativePath = resolved.relativePath
        pageRequest = UUID()
        pageOffset = 0
        jumpOffset = ""
        loadedData = read.data
        totalFileBytes = read.totalBytes
        forceHexMode = false
        imageZoom = 1.0
        baseImageZoom = 1.0
        errorBanner = nil

        let previewData = read.data.count > 16384 ? Data(read.data.prefix(16384)) : read.data
        cachedMagicSignature = InspectorFileSecurity.detectMagicSignature(in: previewData)
        let printableCount = previewData.reduce(0) { count, byte in
            (byte >= 0x20 && byte <= 0x7E) ? (count + 1) : count
        }
        cachedPrintablePercent = previewData.isEmpty
            ? 0
            : Int(round(Double(printableCount) * 100.0 / Double(previewData.count)))

        let formatted = HexDumpCore.format(data: read.data, maxBytes: 16384)
        hexRows = formatted.rows
        hexTruncated = formatted.truncated || read.totalBytes > 16384

        if InspectorFileSecurity.rasterImageExtensions.contains(ext) {
            loadedImage = UIImage(data: read.data)
            svgMarkup = ""
            recomputeJPEGByteEstimate(debounced: false)
        } else if ext == "svg" {
            jpegEstimateTask?.cancel()
            jpegEstimateTask = nil
            isEstimatingJPEG = false
            loadedImage = nil
            cachedJPEGBytes = nil
            svgMarkup = String(data: read.data, encoding: .utf8) ?? ""
        } else {
            jpegEstimateTask?.cancel()
            jpegEstimateTask = nil
            isEstimatingJPEG = false
            loadedImage = nil
            cachedJPEGBytes = nil
            svgMarkup = ""
        }
    }

    private func recomputeJPEGByteEstimate(debounced: Bool = false) {
        jpegEstimateTask?.cancel()
        jpegEstimateTask = nil

        guard let image = loadedImage else {
            cachedJPEGBytes = nil
            isEstimatingJPEG = false
            return
        }

        let targetPath = selectedRelativePath
        let quality = CGFloat(jpegQuality)
        let cgImage = image.cgImage
        let scale = image.scale
        let orientation = image.imageOrientation
        let fallbackData = loadedData
        isEstimatingJPEG = true

        jpegEstimateTask = Task { @MainActor in
            if debounced {
                try? await Task.sleep(nanoseconds: 70_000_000)
            }
            guard !Task.isCancelled else { return }

            let byteCount: Int? = await Task.detached(priority: .utility) { () -> Int? in
                guard !Task.isCancelled else { return nil }
                let img: UIImage?
                if let cgImage {
                    img = UIImage(cgImage: cgImage, scale: scale, orientation: orientation)
                } else {
                    img = UIImage(data: fallbackData)
                }
                return img?.jpegData(compressionQuality: quality)?.count
            }.value

            guard !Task.isCancelled, selectedRelativePath == targetPath else { return }
            cachedJPEGBytes = byteCount
            isEstimatingJPEG = false
        }
    }

    private func exportRasterImage(image: UIImage, asJPEG: Bool) {
        guard !appInteractions.isLocked() else { return }
        guard !selectedRelativePath.isEmpty, !isExportingAsset else { return }
        guard !workspace.isApplyingAgentCheckpoint else {
            errorBanner = preferences.tr("Đang áp dụng Checkpoint, vui lòng thử lại sau.", "A checkpoint operation is running; please wait.")
            return
        }
        let capturedRoot = capturedWorkspaceRoot
        let capturedPath = selectedRelativePath
        guard !capturedRoot.isEmpty,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot else {
            errorBanner = preferences.tr("Workspace đã thay đổi. Mở lại Asset Studio trước khi xuất.", "Workspace changed. Reopen Asset Studio before exporting.")
            return
        }

        let quality = CGFloat(jpegQuality)
        let cgImage = image.cgImage
        let scale = image.scale
        let orientation = image.imageOrientation
        let fallbackData = loadedData
        isExportingAsset = true
        assetExportTask?.cancel()

        assetExportTask = Task { @MainActor in
            defer {
                isExportingAsset = false
                assetExportTask = nil
            }
            let outData: Data? = await Task.detached(priority: .userInitiated) { () -> Data? in
                guard !Task.isCancelled else { return nil }
                let img: UIImage?
                if let cgImage {
                    img = UIImage(cgImage: cgImage, scale: scale, orientation: orientation)
                } else {
                    img = UIImage(data: fallbackData)
                }
                guard let img else { return nil }
                return asJPEG
                    ? img.jpegData(compressionQuality: quality)
                    : img.pngData()
            }.value

            guard !Task.isCancelled, !appInteractions.isLocked() else { return }
            guard !workspace.isApplyingAgentCheckpoint else {
                errorBanner = preferences.tr("Đang áp dụng Checkpoint, vui lòng thử lại sau.", "A checkpoint operation is running; please wait.")
                return
            }
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
                  selectedRelativePath == capturedPath else {
                errorBanner = preferences.tr("Workspace hoặc file đã thay đổi trong lúc xuất ảnh.", "Workspace or selected file changed while exporting image.")
                return
            }
            guard let data = outData else {
                errorBanner = preferences.tr("Không thể mã hóa ảnh.", "Could not encode image.")
                return
            }

            let nsPath = capturedPath as NSString
            let dir = nsPath.deletingLastPathComponent
            let stem = (nsPath.lastPathComponent as NSString).deletingPathExtension
            let outRel = InspectorFileSecurity.uniqueExportRelativePath(
                stem: stem,
                suffix: asJPEG ? "_compressed" : "_export",
                ext: asJPEG ? "jpg" : "png",
                directory: dir,
                workspaceRoot: workspace.rootURL
            )

            guard let resolved = InspectorFileSecurity.resolveSafeOutputFile(relativePath: outRel, workspace: workspace) else {
                errorBanner = preferences.tr("Đường dẫn xuất không hợp lệ.", "Rejected unsafe export path.")
                return
            }

            do {
                try FileManager.default.createDirectory(at: resolved.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: resolved.url, options: .atomic)
                workspace.reloadTree()
                allFiles = InspectorFileSecurity.listSafeWorkspaceFiles(workspace: workspace, includeBinaries: true)
                errorBanner = nil
                statusBanner = preferences.tr(
                    "Đã xuất \(resolved.relativePath) (\(InspectorFileSecurity.humanReadableByteCount(data.count)))",
                    "Exported {0} ({1})", values: ["\(resolved.relativePath)", "\(InspectorFileSecurity.humanReadableByteCount(data.count))"])
            } catch {
                errorBanner = error.localizedDescription
            }
        }
    }

    private func rasterizeSVGToPNG() {
        guard !appInteractions.isLocked(),
              !isExportingAsset,
              !workspace.isApplyingAgentCheckpoint else {
            if !appInteractions.isLocked() && workspace.isApplyingAgentCheckpoint {
                errorBanner = preferences.tr("Đang áp dụng Checkpoint, vui lòng thử lại sau.", "A checkpoint operation is running; please wait.")
            }
            return
        }
        guard !selectedRelativePath.isEmpty else { return }
        let capturedRoot = capturedWorkspaceRoot.isEmpty
            ? WorkspaceManager.canonicalPath(workspace.rootURL)
            : capturedWorkspaceRoot
        let capturedPath = selectedRelativePath
        guard WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot else {
            errorBanner = preferences.tr("Workspace đã thay đổi. Mở lại Asset Studio trước khi kết xuất.", "Workspace changed. Reopen Asset Studio before rasterizing.")
            return
        }

        isExportingAsset = true
        svgSnapshotBox.capturePNG { image in
            defer { isExportingAsset = false }
            guard !appInteractions.isLocked() else { return }
            guard !workspace.isApplyingAgentCheckpoint else {
                errorBanner = preferences.tr("Đang áp dụng Checkpoint, vui lòng thử lại sau.", "A checkpoint operation is running; please wait.")
                return
            }
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
                  selectedRelativePath == capturedPath else {
                errorBanner = preferences.tr("File hoặc workspace đã thay đổi trong lúc kết xuất SVG.", "Workspace or selected file changed while rasterizing SVG.")
                return
            }
            guard let image, let pngData = image.pngData() else {
                errorBanner = preferences.tr("Chưa thể kết xuất SVG sang PNG.", "Could not rasterize SVG to PNG.")
                return
            }

            let nsPath = capturedPath as NSString
            let dir = nsPath.deletingLastPathComponent
            let stem = (nsPath.lastPathComponent as NSString).deletingPathExtension
            let outRel = InspectorFileSecurity.uniqueExportRelativePath(
                stem: stem,
                suffix: "_raster",
                ext: "png",
                directory: dir,
                workspaceRoot: workspace.rootURL
            )

            guard let resolved = InspectorFileSecurity.resolveSafeOutputFile(relativePath: outRel, workspace: workspace) else {
                errorBanner = preferences.tr("Đường dẫn PNG không hợp lệ.", "Rejected unsafe PNG output path.")
                return
            }

            do {
                try FileManager.default.createDirectory(at: resolved.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try pngData.write(to: resolved.url, options: .atomic)
                workspace.reloadTree()
                allFiles = InspectorFileSecurity.listSafeWorkspaceFiles(workspace: workspace, includeBinaries: true)
                errorBanner = nil
                statusBanner = preferences.tr(
                    "Đã kết xuất SVG → \(resolved.relativePath) (\(InspectorFileSecurity.humanReadableByteCount(pngData.count)))",
                    "Rasterized SVG → {0} ({1})", values: ["\(resolved.relativePath)", "\(InspectorFileSecurity.humanReadableByteCount(pngData.count))"])
            } catch {
                errorBanner = error.localizedDescription
            }
        }
    }
}


private struct ByteConverter: View {
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var output = ""
    var body: some View {
        NavigationView {
            Form {
                TextEditor(text: $input).frame(minHeight: 100).autocorrectionDisabled().textInputAutocapitalization(.never)
                if input.utf8.count <= 65536 {
                    Button("Hex → UTF-8") {
                        let chars = input.filter { !$0.isWhitespace }
                        var data = Data()
                        var pos = chars.startIndex
                        output = L10n.tr("Hex không hợp lệ", "Invalid hex")
                        while pos < chars.endIndex {
                            guard let end = chars.index(pos, offsetBy: 2, limitedBy: chars.endIndex),
                                  let byte = UInt8(chars[pos..<end], radix: 16) else { return }
                            data.append(byte)
                            pos = end
                        }
                        output = String(data: data, encoding: .utf8) ?? L10n.tr("Không phải UTF-8", "Invalid UTF-8")
                    }
                    Button("UTF-8 → Hex") { output = input.utf8.map { String(format: "%02x", $0) }.joined(separator: " ") }
                    Button("UTF-8 → Base64") { output = Data(input.utf8).base64EncodedString() }
                    Button("Base64 → UTF-8") {
                        output = Data(base64Encoded: input).flatMap { String(data: $0, encoding: .utf8) } ?? L10n.tr("Dữ liệu không hợp lệ", "Invalid data")
                    }
                } else { Text("Max 64 KiB") }
                Text(output).textSelection(.enabled)
            }
            .font(.system(.body, design: .monospaced))
            .navigationTitle("Hex · UTF-8 · Base64")
            .toolbar { Button(L10n.tr("Đóng", "Close")) { dismiss() } }
        }.navigationViewStyle(.stack)
    }
}
