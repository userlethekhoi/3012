import Photos
import SwiftUI
import UIKit

// MARK: - Native UIKit UIScrollView Pinch-to-Zoom & 2D Pan Stage (iOS 15.0+)

enum ZoomStageCommandKind: Equatable {
    case fit
    case zoomIn
    case zoomOut
}

struct ZoomStageCommand: Equatable {
    let token: Int
    let kind: ZoomStageCommandKind
}

final class CenteredZoomScrollView: UIScrollView {
    var onBoundsSizeChanged: ((CGSize) -> Void)?
    private var lastReportedSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastReportedSize && bounds.width > 1 && bounds.height > 1 {
            lastReportedSize = bounds.size
            onBoundsSizeChanged?(bounds.size)
        }
    }
}

struct CodeSnapLayoutSignature: Equatable {
    let excerptRevision: Int
    let palette: CodeSnapRenderPalette
    let config: CodeSnapConfig
    let languageBadge: String
}

struct ZoomableSnapStageView<Content: View, ContentKey: Equatable>: UIViewRepresentable {
    let contentKey: ContentKey
    let contentSize: CGSize
    let fitTrigger: Int
    let zoomCommand: ZoomStageCommand?
    @Binding var zoomPercent: Int
    @Binding var isAtFitScale: Bool
    let content: Content

    init(
        contentKey: ContentKey,
        contentSize: CGSize,
        fitTrigger: Int,
        zoomCommand: ZoomStageCommand?,
        zoomPercent: Binding<Int>,
        isAtFitScale: Binding<Bool>,
        @ViewBuilder content: () -> Content
    ) {
        self.contentKey = contentKey
        self.contentSize = contentSize
        self.fitTrigger = fitTrigger
        self.zoomCommand = zoomCommand
        self._zoomPercent = zoomPercent
        self._isAtFitScale = isAtFitScale
        self.content = content()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> CenteredZoomScrollView {
        let scrollView = CenteredZoomScrollView()
        scrollView.delegate = context.coordinator
        scrollView.backgroundColor = .clear
        scrollView.clipsToBounds = true
        scrollView.bouncesZoom = true
        scrollView.alwaysBounceVertical = false
        scrollView.alwaysBounceHorizontal = false
        scrollView.showsVerticalScrollIndicator = true
        scrollView.showsHorizontalScrollIndicator = true
        scrollView.decelerationRate = .normal
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.minimumZoomScale = 0.35
        scrollView.maximumZoomScale = 3.0

        let container = UIView()
        container.backgroundColor = .clear
        container.frame = CGRect(origin: .zero, size: safeContentSize(contentSize))
        scrollView.addSubview(container)

        let host = UIHostingController(rootView: AnyView(content.ignoresSafeArea()))
        host.view.backgroundColor = .clear
        host.additionalSafeAreaInsets = .zero
        host.view.frame = container.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(host.view)

        context.coordinator.scrollView = scrollView
        context.coordinator.contentContainerView = container
        context.coordinator.hostingController = host
        context.coordinator.lastContentKey = contentKey
        context.coordinator.lastContentSize = safeContentSize(contentSize)
        context.coordinator.lastFitTrigger = fitTrigger
        context.coordinator.lastCommandToken = zoomCommand?.token ?? 0
        scrollView.contentSize = context.coordinator.lastContentSize

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        context.coordinator.doubleTapGesture = doubleTap

        let coordinator = context.coordinator
        scrollView.onBoundsSizeChanged = { [weak coordinator] newBoundsSize in
            coordinator?.handleScrollViewBoundsChanged(newBoundsSize)
        }

        return scrollView
    }

    func updateUIView(_ scrollView: CenteredZoomScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        let contentChanged = coordinator.lastContentKey != contentKey
        let targetSize = safeContentSize(contentSize)
        let sizeChanged = abs(targetSize.width - coordinator.lastContentSize.width) > 0.5
            || abs(targetSize.height - coordinator.lastContentSize.height) > 0.5

        if contentChanged || sizeChanged {
            coordinator.lastContentKey = contentKey
            coordinator.hostingController?.rootView = AnyView(content.ignoresSafeArea())
        }

        let fitRequested = fitTrigger != coordinator.lastFitTrigger

        if sizeChanged && !scrollView.isZooming {
            coordinator.updateContentSize(targetSize, forceFit: fitRequested || coordinator.wasAtFit || !coordinator.hasPerformedInitialFit)
            coordinator.lastFitTrigger = fitTrigger
        } else if fitRequested && !scrollView.isZooming {
            coordinator.lastFitTrigger = fitTrigger
            coordinator.applyFit(animated: true)
        }

        if let cmd = zoomCommand, cmd.token != coordinator.lastCommandToken {
            coordinator.lastCommandToken = cmd.token
            coordinator.perform(command: cmd.kind)
        }
    }

    static func dismantleUIView(_ scrollView: CenteredZoomScrollView, coordinator: Coordinator) {
        scrollView.delegate = nil
        scrollView.onBoundsSizeChanged = nil
        if let doubleTap = coordinator.doubleTapGesture {
            scrollView.removeGestureRecognizer(doubleTap)
        }
        coordinator.doubleTapGesture = nil
        coordinator.hostingController?.view.removeFromSuperview()
        coordinator.hostingController = nil
        coordinator.contentContainerView?.removeFromSuperview()
        coordinator.contentContainerView = nil
        coordinator.scrollView = nil
    }

    private func safeContentSize(_ size: CGSize) -> CGSize {
        CGSize(width: max(1, size.width), height: max(1, size.height))
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: ZoomableSnapStageView
        weak var scrollView: CenteredZoomScrollView?
        var contentContainerView: UIView?
        var hostingController: UIHostingController<AnyView>?
        weak var doubleTapGesture: UITapGestureRecognizer?

        var lastContentKey: ContentKey?
        var lastContentSize: CGSize = CGSize(width: 1, height: 1)
        var lastFitTrigger: Int = 0
        var lastCommandToken: Int = 0
        var hasPerformedInitialFit: Bool = false
        var wasAtFit: Bool = true
        private var lastReportedPercent: Int = 100
        private var lastReportedAtFit: Bool = true
        private var isSuppressingZoomDelegate: Bool = false

        init(parent: ZoomableSnapStageView) {
            self.parent = parent
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            contentContainerView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            guard !isSuppressingZoomDelegate else { return }
            centerContent(in: scrollView)
            syncZoomState(from: scrollView)
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            centerContent(in: scrollView)
            syncZoomState(from: scrollView)
        }

        func handleScrollViewBoundsChanged(_ boundsSize: CGSize) {
            guard let scrollView = scrollView else { return }
            updateMinMaxScales(for: boundsSize, contentSize: lastContentSize, in: scrollView)
            if !hasPerformedInitialFit {
                hasPerformedInitialFit = true
                applyFit(animated: false)
            } else if wasAtFit && !scrollView.isZooming {
                applyFit(animated: false)
            } else {
                centerContent(in: scrollView)
                syncZoomState(from: scrollView)
            }
        }

        func updateContentSize(_ newSize: CGSize, forceFit: Bool) {
            guard let scrollView = scrollView, let container = contentContainerView else { return }
            let previousScale = scrollView.zoomScale
            lastContentSize = newSize

            let wasSuppressing = isSuppressingZoomDelegate
            isSuppressingZoomDelegate = true
            defer { isSuppressingZoomDelegate = wasSuppressing }

            // Always reset zoomScale to 1.0 before modifying frame (avoids transform/frame corruption)
            scrollView.zoomScale = 1.0
            container.transform = .identity
            container.frame = CGRect(origin: .zero, size: newSize)
            hostingController?.view.frame = container.bounds
            scrollView.contentSize = newSize

            let boundsSize = scrollView.bounds.size
            guard boundsSize.width > 1 && boundsSize.height > 1 else {
                return
            }

            let fitScale = updateMinMaxScales(for: boundsSize, contentSize: newSize, in: scrollView)
            if forceFit {
                hasPerformedInitialFit = true
                scrollView.zoomScale = fitScale
                wasAtFit = true
                centerContent(in: scrollView)
                scrollView.contentOffset = CGPoint(x: -scrollView.contentInset.left, y: -scrollView.contentInset.top)
            } else {
                let clamped = min(max(previousScale, scrollView.minimumZoomScale), scrollView.maximumZoomScale)
                scrollView.zoomScale = clamped
                wasAtFit = abs(clamped - fitScale) < 0.04
                centerContent(in: scrollView)
            }
            syncZoomState(from: scrollView)
        }

        @discardableResult
        func updateMinMaxScales(for boundsSize: CGSize, contentSize: CGSize, in scrollView: UIScrollView) -> CGFloat {
            let fitScale = computeFitScale(for: boundsSize, contentSize: contentSize)
            // Spec baseline min is 0.35; allow lower min only when wide/tall cards need smaller fitScale to avoid clipping
            scrollView.minimumZoomScale = min(0.35, max(0.12, fitScale * 0.92))
            scrollView.maximumZoomScale = 3.0
            return fitScale
        }

        func computeFitScale(for boundsSize: CGSize, contentSize: CGSize) -> CGFloat {
            guard boundsSize.width > 4, boundsSize.height > 4, contentSize.width > 1, contentSize.height > 1 else {
                return 1.0
            }
            let insetMargin: CGFloat = 20
            let availW = max(24, boundsSize.width - insetMargin)
            let availH = max(24, boundsSize.height - insetMargin)
            let scaleX = availW / contentSize.width
            let scaleY = availH / contentSize.height
            return max(0.12, min(1.0, min(scaleX, scaleY)))
        }

        func applyFit(animated: Bool) {
            guard let scrollView = scrollView else { return }
            let boundsSize = scrollView.bounds.size
            guard boundsSize.width > 1 && boundsSize.height > 1 else { return }
            let fitScale = updateMinMaxScales(for: boundsSize, contentSize: lastContentSize, in: scrollView)
            wasAtFit = true

            let wasSuppressing = isSuppressingZoomDelegate
            isSuppressingZoomDelegate = true
            defer { isSuppressingZoomDelegate = wasSuppressing }

            if animated {
                UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
                    scrollView.zoomScale = fitScale
                    self.centerContent(in: scrollView)
                    scrollView.contentOffset = CGPoint(x: -scrollView.contentInset.left, y: -scrollView.contentInset.top)
                }
            } else {
                scrollView.zoomScale = fitScale
                centerContent(in: scrollView)
                scrollView.contentOffset = CGPoint(x: -scrollView.contentInset.left, y: -scrollView.contentInset.top)
            }
            syncZoomState(from: scrollView)
        }

        func perform(command: ZoomStageCommandKind) {
            guard let scrollView = scrollView else { return }
            switch command {
            case .fit:
                applyFit(animated: true)
            case .zoomIn:
                let nextScale = min(scrollView.maximumZoomScale, scrollView.zoomScale * 1.25)
                scrollView.setZoomScale(nextScale, animated: true)
            case .zoomOut:
                let nextScale = max(scrollView.minimumZoomScale, scrollView.zoomScale / 1.25)
                scrollView.setZoomScale(nextScale, animated: true)
            }
        }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let scrollView = scrollView, let container = contentContainerView else { return }
            let fitScale = computeFitScale(for: scrollView.bounds.size, contentSize: lastContentSize)
            let currentlyAtFit = abs(scrollView.zoomScale - fitScale) < 0.05

            if !currentlyAtFit {
                applyFit(animated: true)
            } else {
                // Toggle cleanly to 100% (1.0), or 1.6x if card already fits at 100%
                let targetScale: CGFloat = (fitScale < 0.94) ? 1.0 : 1.6
                let clampedTarget = min(max(targetScale, scrollView.minimumZoomScale), scrollView.maximumZoomScale)
                let tapInContent = recognizer.location(in: container)
                let width = scrollView.bounds.width / clampedTarget
                let height = scrollView.bounds.height / clampedTarget
                let zoomRect = CGRect(
                    x: tapInContent.x - width * 0.5,
                    y: tapInContent.y - height * 0.5,
                    width: width,
                    height: height
                )
                scrollView.zoom(to: zoomRect, animated: true)
            }
        }

        func centerContent(in scrollView: UIScrollView) {
            let boundsSize = scrollView.bounds.size
            guard boundsSize.width > 0 && boundsSize.height > 0, let container = contentContainerView else { return }
            let contentFrame = container.frame
            let insetX = max(0, (boundsSize.width - contentFrame.width) * 0.5)
            let insetY = max(0, (boundsSize.height - contentFrame.height) * 0.5)
            scrollView.contentInset = UIEdgeInsets(top: insetY, left: insetX, bottom: insetY, right: insetX)
        }

        private func syncZoomState(from scrollView: UIScrollView) {
            let fitScale = computeFitScale(for: scrollView.bounds.size, contentSize: lastContentSize)
            let atFit = abs(scrollView.zoomScale - fitScale) < 0.04
            wasAtFit = atFit
            let pct = max(1, Int(round(scrollView.zoomScale * 100.0)))
            if pct != lastReportedPercent || atFit != lastReportedAtFit {
                lastReportedPercent = pct
                lastReportedAtFit = atFit
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.parent.zoomPercent = pct
                    self.parent.isAtFitScale = atFit
                }
            }
        }
    }
}
