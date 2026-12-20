import Photos
import SwiftUI
import UIKit

extension CodeSnapPreviewSheet {
    // MARK: - Fullscreen Interactive Preview Modal
    @ViewBuilder
    func fullscreenPreviewModal(
        layout: CodeSnapResolvedLayout,
        contentRevision: Int,
        excerpt: CodeSnapExcerpt,
        palette: IDEColorPalette
    ) -> some View {
        let stageContentSize = CGSize(
            width: CGFloat(layout.metrics.logicalCanvasWidth),
            height: CGFloat(layout.metrics.logicalCanvasHeight)
        )

        ZStack {
            Color(uiColor: .systemBackground)
                .ignoresSafeArea()
            if config.background.isTransparent {
                checkerboardPattern
                    .opacity(0.24)
                    .ignoresSafeArea()
            }

            ZoomableSnapStageView(
                contentKey: contentRevision,
                contentSize: stageContentSize,
                fitTrigger: fullscreenFitTrigger,
                zoomCommand: fullscreenZoomCommand,
                zoomPercent: $fullscreenZoomPercent,
                isAtFitScale: $fullscreenIsAtFit
            ) {
                livePreviewCanvas(layout: layout, palette: palette)
            }
            .ignoresSafeArea(edges: .horizontal)

            VStack {
                // Top Bar
                HStack(spacing: 8) {
                    Text("L\(excerpt.startLineNumber)–\(excerpt.endLineNumber) • \(Int(layout.cardWidth))pt • \(config.aspectRatio.title) • @3x")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial)
                        .clipShape(Capsule())

                    Spacer()

                    Button {
                        copySnapshotToClipboard(excerpt: excerpt, palette: palette)
                    } label: {
                        HStack(spacing: 4) {
                            if isExporting && activeExportAction == .copy {
                                ProgressView()
                                    .scaleEffect(0.75)
                            } else {
                                Image(systemName: "doc.on.clipboard")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            Text(preferences.tr("Sao chép", "Copy"))
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isExporting)

                    Button {
                        showFullscreenPreview = false
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .bold))
                            Text(preferences.tr("Đóng", "Done"))
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)

                if let notice = exportNotice, !notice.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: exportIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(exportIsError ? .orange : .green)
                        Text(notice)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(exportIsError ? .orange : .primary)
                            .lineLimit(2)
                        Button {
                            exportNotice = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())
                    .shadow(color: Color.black.opacity(0.14), radius: 6, y: 2)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                }

                Spacer()

                // Bottom Floating Toolbar
                HStack(spacing: 8) {
                    // Width nudge
                    HStack(spacing: 3) {
                        Button {
                            adjustCardWidth(delta: -40, currentResolvedWidth: layout.cardWidth)
                        } label: {
                            Text("−40")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 5)
                        }
                        .buttonStyle(.plain)

                        Button {
                            config.manualCardWidth = nil
                            fullscreenFitTrigger += 1
                        } label: {
                            Text(config.manualCardWidth == nil ? "Auto" : "\(Int(layout.cardWidth))pt")
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundColor(config.manualCardWidth == nil ? .secondary : .accentColor)
                        }
                        .buttonStyle(.plain)

                        Button {
                            adjustCardWidth(delta: 40, currentResolvedWidth: layout.cardWidth)
                        } label: {
                            Text("+40")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 5)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())

                    // Zoom & Wrap controls
                    HStack(spacing: 2) {
                        Button {
                            sendStageZoom(.zoomOut, fullscreen: true)
                        } label: {
                            Image(systemName: "minus")
                                .font(.system(size: 12, weight: .bold))
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)

                        Button {
                            sendStageZoom(.fit, fullscreen: true)
                        } label: {
                            Text(fullscreenIsAtFit ? "Fit" : "\(fullscreenZoomPercent)%")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .frame(minWidth: 38, minHeight: 28)
                        }
                        .buttonStyle(.plain)

                        Button {
                            sendStageZoom(.zoomIn, fullscreen: true)
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .bold))
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)

                        Rectangle()
                            .fill(Color.secondary.opacity(0.3))
                            .frame(width: 1, height: 16)
                            .padding(.horizontal, 2)

                        Button {
                            config.wordWrap.toggle()
                            fullscreenFitTrigger += 1
                        } label: {
                            Text(L10n.tr("Ngắt dòng", "Wrap"))
                                .font(.system(size: 11, weight: .bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(config.wordWrap ? Color.accentColor.opacity(0.22) : Color.clear)
                                .foregroundColor(config.wordWrap ? .accentColor : .secondary)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())
                }
                .padding(.bottom, 16)
            }
        }
    }
}
