import Darwin
import Foundation
import Photos
import SwiftUI
import UIKit

extension EcosystemMarketplaceSheet {
    // MARK: - Tab 2: Community Marketplace (#41)

    private var combinedMarketplaceCatalog: [MarketplaceCatalogItem] {
        var merged = CommunityMarketplaceCore.builtInCatalog
        let existingLower = Set(merged.map { $0.id.lowercased() })
        for remote in remoteCatalogItems {
            if !existingLower.contains(remote.id.lowercased()) {
                merged.append(remote)
            }
        }
        return merged
    }

    private var filteredMarketplaceItems: [MarketplaceCatalogItem] {
        CommunityMarketplaceCore.filterCatalog(
            combinedMarketplaceCatalog,
            kind: selectedMarketplaceFilter,
            query: marketplaceQuery
        )
    }

    var marketplaceTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Search & Category Pills
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.secondary)
                        TextField(
                            L10n.tr("Tìm theme, AI skill hoặc template...", "Search themes, AI skills, or templates..."),
                            text: $marketplaceQuery
                        )
                        .font(.system(size: 13))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(8)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            marketplaceFilterPill(title: L10n.tr("Tất cả", "All"), kind: nil)
                            marketplaceFilterPill(title: L10n.tr("Themes", "Themes"), kind: .theme)
                            marketplaceFilterPill(title: L10n.tr("Skills", "Skills"), kind: .skill)
                            marketplaceFilterPill(title: L10n.tr("Templates", "Templates"), kind: .template)
                        }
                    }

                    if !customAccentHex.isEmpty {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(Color(hex: customAccentHex))
                                .frame(width: 12, height: 12)
                            Text(L10n.tr("Accent đang áp dụng: ", "Active Custom Accent: ") + customAccentHex)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundColor(.secondary)
                            Spacer()
                            Button(L10n.tr("Đặt lại", "Reset")) {
                                applyCustomAccentHex("")
                                actionNotice = L10n.tr("Đã khôi phục màu nhấn theo Theme gốc.", "Restored default theme accent.")
                            }
                            .font(.system(size: 11.5, weight: .semibold))
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Optional Remote HTTPS Community Index
                VStack(alignment: .leading, spacing: 8) {
                    sectionHeader(L10n.tr("Nguồn Catalog HTTPS mở (tùy chọn)", "Remote HTTPS Index (Optional)"), icon: "globe")
                    HStack(spacing: 8) {
                        TextField("https://.../catalog.json", text: $remoteCatalogURL)
                            .font(.system(size: 12, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .padding(8)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground))
                            .cornerRadius(8)

                        Button {
                            fetchRemoteMarketplaceCatalog()
                        } label: {
                            if isFetchingCatalog {
                                ProgressView().scaleEffect(0.8)
                            } else {
                                Text(L10n.tr("Tải", "Fetch"))
                                    .font(.system(size: 12, weight: .bold))
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isFetchingCatalog)
                    }
                    if !remoteCatalogItems.isEmpty {
                        HStack {
                            Text(L10n.tr("Đã nạp thêm \(remoteCatalogItems.count) mục cộng đồng.", "Loaded {0} remote item(s).", values: ["\(remoteCatalogItems.count)"]))
                                .font(.system(size: 11))
                                .foregroundColor(.green)
                            Spacer()
                            Button(L10n.tr("Xóa nguồn ngoài", "Clear Remote")) {
                                remoteCatalogItems = []
                            }
                            .font(.system(size: 11, weight: .semibold))
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Catalog Cards
                let items = filteredMarketplaceItems
                if items.isEmpty {
                    Text(L10n.tr("Không tìm thấy mục phù hợp.", "No matching marketplace entries."))
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                } else {
                    ForEach(items) { item in
                        marketplaceItemCard(item)
                    }
                }
            }
            .padding(14)
        }
    }

    @ViewBuilder
    private func marketplaceFilterPill(title: String, kind: MarketplaceItemKind?) -> some View {
        let active = selectedMarketplaceFilter == kind
        Button {
            selectedMarketplaceFilter = kind
        } label: {
            Text(title)
                .font(.system(size: 12, weight: active ? .bold : .medium))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(active ? Color.accentColor : Color(uiColor: .tertiarySystemGroupedBackground))
                .foregroundColor(active ? .white : .primary)
                .cornerRadius(8)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func marketplaceItemCard(_ item: MarketplaceCatalogItem) -> some View {
        let isExpanded = expandedMarketplaceID == item.id
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                marketplaceKindIcon(item)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.name)
                            .font(.system(size: 13.5, weight: .bold))
                            .lineLimit(1)
                        Text("v\(item.version)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    Text(item.summary)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .lineLimit(3)
                    Text("\(item.author) • \(item.tags.prefix(4).joined(separator: ", "))")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button {
                    installMarketplaceItem(item)
                } label: {
                    Text(installButtonLabel(for: item.kind))
                        .font(.system(size: 11.5, weight: .bold))
                }
                .buttonStyle(.borderedProminent)
                .disabled(isInstallingItem && item.kind != .theme)
            }

            if item.kind == .template {
                HStack(spacing: 8) {
                    Text(L10n.tr("Thư mục đích:", "Folder:"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                    TextField(defaultFolderName(for: item), text: templateFolderBinding(for: item))
                        .font(.system(size: 11.5, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(6)
                }
            }

            HStack(spacing: 12) {
                if item.kind == .skill || item.kind == .template {
                    Button {
                        expandedMarketplaceID = isExpanded ? nil : item.id
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10))
                            Text(isExpanded
                                 ? L10n.tr("Ẩn chi tiết", "Hide Details")
                                 : L10n.tr("Xem trước nội dung", "Inspect Contents"))
                                .font(.system(size: 11, weight: .semibold))
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.accentColor)
                }

                if let urlStr = item.homepageURL,
                   ecosystemIsSafePublicHTTPSURL(urlStr),
                   let url = URL(string: urlStr) {
                    Button {
                        guard !appInteractions.isLocked() else { return }
                        UIApplication.shared.open(url, options: [:], completionHandler: nil)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 10.5))
                            Text(L10n.tr("Trang nguồn", "Homepage"))
                                .font(.system(size: 11))
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.secondary)
                }
            }

            if isExpanded {
                if let skillText = item.skillMarkdown {
                    Text(boundedPreview(skillText))
                        .font(.system(size: 11, design: .monospaced))
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)
                } else if !item.templateFiles.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(item.templateFiles, id: \.relativePath) { file in
                            Text("• \(file.relativePath) (\(file.content.utf8.count) B)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(8)
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    @ViewBuilder
    private func marketplaceKindIcon(_ item: MarketplaceCatalogItem) -> some View {
        switch item.kind {
        case .theme:
            let hex = item.accentHex ?? "#38BDF8"
            Circle()
                .fill(Color(hex: hex))
                .frame(width: 28, height: 28)
                .overlay(
                    Image(systemName: "paintbrush.fill")
                        .font(.system(size: 12))
                        .foregroundColor(.white)
                )
        case .skill:
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.purple.opacity(0.18))
                .frame(width: 28, height: 28)
                .overlay(
                    Image(systemName: "terminal")
                        .font(.system(size: 13))
                        .foregroundColor(.purple)
                )
        case .template:
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.blue.opacity(0.18))
                .frame(width: 28, height: 28)
                .overlay(
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 13))
                        .foregroundColor(.blue)
                )
        }
    }

    private func installButtonLabel(for kind: MarketplaceItemKind) -> String {
        switch kind {
        case .theme: return L10n.tr("Áp dụng", "Apply")
        case .skill: return L10n.tr("Cài Skill", "Install")
        case .template: return L10n.tr("Tạo mẫu", "Create")
        }
    }
}
