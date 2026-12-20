import Darwin
import Foundation
import Photos
import SwiftUI
import UIKit

extension EcosystemMarketplaceSheet {
    // MARK: - Tab 3: Project Showcase & Changelog Generator (#42)

    private var showcaseGeneratedMarkdown: String {
        ShowcaseCardCore.generateMarkdown(
            stats: showcaseStats,
            style: selectedShowcaseStyle,
            versionTag: showcaseVersionTag,
            tagline: showcaseTagline,
            mermaidDiagram: showcaseMermaid
        )
    }

    var showcaseTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Header & Rescan Controls
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        sectionHeader(L10n.tr("Trình tạo Thẻ Showcase & Changelog", "Project Showcase & Changelog"), icon: "square.stack.3d.up.fill")
                        Spacer()
                        Button {
                            triggerWorkspaceShowcaseScan()
                        } label: {
                            HStack(spacing: 4) {
                                if isScanningShowcase {
                                    ProgressView().scaleEffect(0.75)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                                Text(L10n.tr("Quét lại", "Rescan"))
                            }
                            .font(.system(size: 11.5, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .disabled(isScanningShowcase)
                    }

                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("Phiên bản", "Version Tag"))
                                .font(.system(size: 11, weight: .semibold))
                            TextField("v1.0.0", text: $showcaseVersionTag)
                                .font(.system(size: 12.5, design: .monospaced))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .padding(8)
                                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                                .cornerRadius(8)
                        }
                        .frame(width: 116)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("Mô tả ngắn (Tagline)", "Tagline"))
                                .font(.system(size: 11, weight: .semibold))
                            TextField(
                                L10n.tr("Built & shipped from 3012 IDE", "Built & shipped from 3012 IDE"),
                                text: $showcaseTagline
                            )
                            .font(.system(size: 12.5))
                            .padding(8)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground))
                            .cornerRadius(8)
                        }
                    }

                    Button {
                        refreshCachedShowcaseCardImage()
                        actionNotice = L10n.tr("Đã cập nhật thẻ PNG 1200×630.", "Refreshed 1200×630 PNG card.")
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "photo")
                            Text(L10n.tr("Cập nhật ảnh thẻ 1200×630", "Refresh 1200×630 Card Image"))
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                    }
                    .buttonStyle(.bordered)

                    if showcaseTruncated {
                        Text(L10n.tr("Đã quét tối đa 600 tệp nguồn an toàn (tự động bỏ qua tệp nhạy cảm & nhị phân).", "Scanned up to 600 safe source files (sensitive & binary files automatically skipped)."))
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                    }
                }
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Cached 1200x630 PNG Card Preview (NEVER rendered inside body!)
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader(L10n.tr("Ảnh Showcase 1200×630 (OpenGraph PNG)", "1200×630 Showcase Card (PNG)"), icon: "photo")

                    if let cardImg = renderedShowcaseImage {
                        Image(uiImage: cardImg)
                            .resizable()
                            .aspectRatio(1200.0 / 630.0, contentMode: .fit)
                            .cornerRadius(12)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                            )

                        HStack(spacing: 8) {
                            Button {
                                copyShowcasePNG()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "doc.on.doc")
                                    Text(L10n.tr("Copy PNG", "Copy PNG"))
                                }
                                .font(.system(size: 12.5, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                            }
                            .buttonStyle(.bordered)

                            Button {
                                saveShowcasePNGToPhotos()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "square.and.arrow.down")
                                    Text(L10n.tr("Lưu vào Ảnh", "Save to Photos"))
                                }
                                .font(.system(size: 12.5, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    } else {
                        Text(L10n.tr("Đang chuẩn bị ảnh thẻ...", "Preparing showcase card image..."))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    }
                }
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Markdown & Post Generator
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        sectionHeader(L10n.tr("Bài đăng & Changelog", "Post & Changelog"), icon: "doc.on.doc")
                        Spacer()
                        Button {
                            UIPasteboard.general.string = showcaseGeneratedMarkdown
                            actionNotice = L10n.tr("Đã sao chép Markdown!", "Copied Markdown to clipboard!")
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "doc.on.doc")
                                Text(L10n.tr("Copy Markdown", "Copy Markdown"))
                            }
                            .font(.system(size: 11.5, weight: .bold))
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    Picker(L10n.tr("Kiểu", "Style"), selection: $selectedShowcaseStyle) {
                        Text("README").tag(ShowcasePostStyle.githubReadme)
                        Text("LinkedIn").tag(ShowcasePostStyle.linkedIn)
                        Text(L10n.tr("Chuỗi bài viết X", "X Thread")).tag(ShowcasePostStyle.xThread)
                        Text(L10n.tr("Lịch sử thay đổi", "Changelog")).tag(ShowcasePostStyle.releaseChangelog)
                    }
                    .pickerStyle(.segmented)

                    ScrollView {
                        Text(boundedPreview(showcaseGeneratedMarkdown))
                            .font(.system(size: 11.5, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 220)
                    .padding(10)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(8)
                }
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Mermaid Architecture Diagram Preview
                if !showcaseMermaid.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            sectionHeader(L10n.tr("Sơ đồ kiến trúc Mermaid", "Mermaid Architecture"), icon: "network")
                            Spacer()
                            Button {
                                UIPasteboard.general.string = showcaseMermaid
                                actionNotice = L10n.tr("Đã sao chép mã Mermaid.", "Copied Mermaid diagram.")
                            } label: {
                                Text(L10n.tr("Copy Mermaid", "Copy Mermaid"))
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .buttonStyle(.bordered)
                        }

                        ScrollView {
                            Text(showcaseMermaid)
                                .font(.system(size: 11, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 150)
                        .padding(10)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)
                    }
                    .padding(14)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)
                }
            }
            .padding(14)
        }
    }
}
