import SwiftUI
import UIKit
import Runestone

public struct CompletionReplacementRequest: Equatable {
    public let token: Int
    public let range: NSRange
    public let replacement: String
    public let cursorOffset: Int?

    public init(token: Int, range: NSRange, replacement: String, cursorOffset: Int? = nil) {
        self.token = token
        self.range = range
        self.replacement = replacement
        self.cursorOffset = cursorOffset
    }
}

public struct JumpToLineRequest: Equatable {
    public let token: Int
    public let line: Int // 1-based line number

    public init(token: Int, line: Int) {
        self.token = token
        self.line = line
    }
}

public enum EditorQuickActionKind: Equatable {
    case undo
    case redo
    case copy
    case paste
    case cut
    case selectAll
    case duplicateLine
    case deleteLine
    case toggleComment
    case moveLineUp
    case moveLineDown
    case moveLeft
    case moveRight
    case moveUp
    case moveDown
    case moveLineStart
    case moveLineEnd

    public var isMutating: Bool {
        switch self {
        case .copy, .selectAll, .moveLeft, .moveRight, .moveUp, .moveDown, .moveLineStart, .moveLineEnd:
            return false
        case .undo, .redo, .paste, .cut, .duplicateLine, .deleteLine, .toggleComment, .moveLineUp, .moveLineDown:
            return true
        }
    }
}

public struct SelectRangeRequest: Equatable {
    public let token: Int
    public let range: NSRange

    public init(token: Int, range: NSRange) {
        self.token = token
        self.range = range
    }
}

public struct EditorQuickActionRequest: Equatable {
    public let token: Int
    public let kind: EditorQuickActionKind

    public init(token: Int, kind: EditorQuickActionKind) {
        self.token = token
        self.kind = kind
    }
}

public struct RunestoneEditorView: UIViewRepresentable {
    public var isEditable: Bool
    public let fileURL: URL
    public let text: String
    public let language: CodeLanguage
    @ObservedObject public var preferences: EditorPreferences
    public var initialSelection: NSRange?
    public var highlightedRanges: [HighlightedRange]
    public var completionGhostSuggestion: CompletionCandidate?
    public var ghostSuggestion: String? = nil
    public var completionRequest: CompletionReplacementRequest?
    public var jumpRequest: JumpToLineRequest?
    public var selectRangeRequest: SelectRangeRequest?
    public var quickActionRequest: EditorQuickActionRequest?
    public var toggleCommentToken: Int
    public var onAcceptPrimaryCompletion: () -> Bool
    public var onTextChange: (String, NSRange) -> Void
    public var onSelectionChange: (NSRange) -> Void
    public var onToggleAI: () -> Void
    public var onTriggerGoToLine: () -> Void
    public var onTriggerFindBar: (() -> Void)?
    public var onEditingChanged: ((Bool) -> Void)?
    public var onAcceptGhostSuggestion: (() -> Void)? = nil
    public var onDismissGhostSuggestion: (() -> Void)? = nil

    public init(
        fileURL: URL,
        text: String,
        language: CodeLanguage,
        preferences: EditorPreferences,
        isEditable: Bool = true,
        initialSelection: NSRange? = nil,
        highlightedRanges: [HighlightedRange] = [],
        ghostSuggestion: CompletionCandidate? = nil,
        completionRequest: CompletionReplacementRequest? = nil,
        jumpRequest: JumpToLineRequest? = nil,
        selectRangeRequest: SelectRangeRequest? = nil,
        quickActionRequest: EditorQuickActionRequest? = nil,
        toggleCommentToken: Int = 0,
        onAcceptPrimaryCompletion: @escaping () -> Bool = { false },
        onTextChange: @escaping (String, NSRange) -> Void,
        onSelectionChange: @escaping (NSRange) -> Void,
        onToggleAI: @escaping () -> Void,
        onTriggerGoToLine: @escaping () -> Void = {},
        onTriggerFindBar: (() -> Void)? = nil,
        onEditingChanged: ((Bool) -> Void)? = nil,
        inlineGhostSuggestion: String? = nil,
        onAcceptGhostSuggestion: (() -> Void)? = nil,
        onDismissGhostSuggestion: (() -> Void)? = nil
    ) {
        self.isEditable = isEditable
        self.fileURL = fileURL
        self.text = text
        self.language = language
        self.preferences = preferences
        self.initialSelection = initialSelection
        self.highlightedRanges = highlightedRanges
        self.completionGhostSuggestion = ghostSuggestion
        self.ghostSuggestion = inlineGhostSuggestion
        self.completionRequest = completionRequest
        self.jumpRequest = jumpRequest
        self.selectRangeRequest = selectRangeRequest
        self.quickActionRequest = quickActionRequest
        self.toggleCommentToken = toggleCommentToken
        self.onAcceptPrimaryCompletion = onAcceptPrimaryCompletion
        self.onTextChange = onTextChange
        self.onSelectionChange = onSelectionChange
        self.onToggleAI = onToggleAI
        self.onTriggerGoToLine = onTriggerGoToLine
        self.onTriggerFindBar = onTriggerFindBar
        self.onEditingChanged = onEditingChanged
        self.onAcceptGhostSuggestion = onAcceptGhostSuggestion
        self.onDismissGhostSuggestion = onDismissGhostSuggestion
    }

    public init(
        fileURL: URL,
        text: String,
        language: CodeLanguage,
        preferences: EditorPreferences,
        isEditable: Bool = true,
        initialSelection: NSRange? = nil,
        highlightedRanges: [HighlightedRange] = [],
        completionRequest: CompletionReplacementRequest? = nil,
        jumpRequest: JumpToLineRequest? = nil,
        selectRangeRequest: SelectRangeRequest? = nil,
        quickActionRequest: EditorQuickActionRequest? = nil,
        toggleCommentToken: Int = 0,
        onAcceptPrimaryCompletion: @escaping () -> Bool = { false },
        onTextChange: @escaping (String, NSRange) -> Void,
        onSelectionChange: @escaping (NSRange) -> Void,
        onToggleAI: @escaping () -> Void,
        onTriggerGoToLine: @escaping () -> Void = {},
        onTriggerFindBar: (() -> Void)? = nil,
        onEditingChanged: ((Bool) -> Void)? = nil,
        ghostSuggestion: String?,
        onAcceptGhostSuggestion: (() -> Void)? = nil,
        onDismissGhostSuggestion: (() -> Void)? = nil
    ) {
        self.isEditable = isEditable
        self.fileURL = fileURL
        self.text = text
        self.language = language
        self.preferences = preferences
        self.initialSelection = initialSelection
        self.highlightedRanges = highlightedRanges
        self.completionGhostSuggestion = nil
        self.ghostSuggestion = ghostSuggestion
        self.completionRequest = completionRequest
        self.jumpRequest = jumpRequest
        self.selectRangeRequest = selectRangeRequest
        self.quickActionRequest = quickActionRequest
        self.toggleCommentToken = toggleCommentToken
        self.onAcceptPrimaryCompletion = onAcceptPrimaryCompletion
        self.onTextChange = onTextChange
        self.onSelectionChange = onSelectionChange
        self.onToggleAI = onToggleAI
        self.onTriggerGoToLine = onTriggerGoToLine
        self.onTriggerFindBar = onTriggerFindBar
        self.onEditingChanged = onEditingChanged
        self.onAcceptGhostSuggestion = onAcceptGhostSuggestion
        self.onDismissGhostSuggestion = onDismissGhostSuggestion
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func makeUIView(context: Context) -> TextView {
        let textView = TextView()
        textView.isEditable = isEditable
        textView.editorDelegate = context.coordinator
        textView.autocorrectionType = .no
        textView.autocapitalizationType = .none
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.spellCheckingType = .no
        if #available(iOS 16.0, *) {
            textView.isFindInteractionEnabled = true
        }
        textView.lineSelectionDisplayType = .line
        textView.characterPairs = BasicPair.defaultPairs
        textView.characterPairTrailingComponentDeletionMode = .immediatelyFollowingLeadingComponent
        textView.verticalOverscrollFactor = 0.35
        textView.contentInsetAdjustmentBehavior = .never
        textView.alwaysBounceVertical = true
        textView.textContainerInset = UIEdgeInsets(top: 10, left: 6, bottom: 42, right: 10)

        let coord = context.coordinator
        let prefs = preferences
        let codingBar = ProCodingAccessoryBar()
        codingBar.targetTextView = textView
        codingBar.tabWidthProvider = { [weak prefs] in prefs?.tabWidth ?? 2 }
        codingBar.commentPrefixProvider = { [weak coord] in
            coord?.parent.language.lineCommentPrefix ?? "// "
        }
        codingBar.languageProvider = { [weak coord] in
            coord?.parent.language ?? .plainText
        }
        codingBar.onAcceptPrimaryCompletion = { [weak coord] in
            guard let coord, coord.documentGate.acceptsEdits(for: coord.parent.fileURL.standardizedFileURL.path) else { return false }
            return coord.parent.onAcceptPrimaryCompletion()
        }
        codingBar.onAcceptGhostSuggestion = { [weak coord] in
            guard let coord else { return }
            MainActor.assumeIsolated {
                _ = coord.acceptActiveInlineGhostSuggestion()
            }
        }
        codingBar.onTriggerAI = { [weak coord] in
            coord?.parent.onToggleAI()
        }
        codingBar.onTriggerFind = { [weak coord, weak textView] in
            if let customFind = coord?.parent.onTriggerFindBar {
                customFind()
            } else if #available(iOS 16.0, *) {
                textView?.findInteraction?.presentFindNavigator(showingReplace: true)
            }
        }
        codingBar.onTriggerGoToLine = { [weak coord] in
            coord?.parent.onTriggerGoToLine()
        }
        codingBar.onAfterProgrammaticEdit = { [weak coord] tv in
            guard let coord, coord.documentGate.acceptsEdits(for: coord.parent.fileURL.standardizedFileURL.path) else { return }
            coord.isInternalEdit = true
            coord.lastKnownText = tv.text
            MainActor.assumeIsolated {
                coord.dismissActiveInlineGhostSuggestion()
            }
            coord.parent.onTextChange(tv.text, tv.selectedRange)
            MainActor.assumeIsolated {
                coord.updateGhostOverlay(in: tv)
            }
            DispatchQueue.main.async {
                coord.isInternalEdit = false
            }
        }
        textView.inputAccessoryView = codingBar
        coord.codingBar = codingBar

        let ghostView = GhostCompletionOverlayView()
        ghostView.isHidden = true
        ghostView.onTapAccept = { [weak coord] in
            guard let coord, coord.documentGate.acceptsEdits(for: coord.parent.fileURL.standardizedFileURL.path) else { return }
            let acceptedInline = MainActor.assumeIsolated {
                coord.acceptActiveInlineGhostSuggestion()
            }
            if acceptedInline {
                return
            }
            _ = coord.parent.onAcceptPrimaryCompletion()
        }
        textView.addSubview(ghostView)
        coord.ghostView = ghostView

        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        textView.addGestureRecognizer(pinch)

        applyAppearance(to: textView)
        context.coordinator.loadedAppearanceSignature = "\(preferences.themeSignature)|\(preferences.fontName)|\(Int(preferences.fontSize * 2))"
        context.coordinator.loadedUIOptionsSignature = uiOptionsSignature
        context.coordinator.loadState(into: textView, fileURL: fileURL, code: text, language: language, theme: preferences.makeRunestoneTheme(), restoreSelection: initialSelection)
        return textView
    }

    private var uiOptionsSignature: String {
        "\(preferences.themeSignature)|\(preferences.showLineNumbers)|\(preferences.wordWrap)|\(preferences.enableCodeFolding)|\(preferences.showInvisibleCharacters)|\(Int(preferences.lineHeightMultiplier * 100))|\(preferences.tabWidth)|\(language.rawValue)"
    }

    public func updateUIView(_ textView: TextView, context: Context) {
        context.coordinator.parent = self
        let gateAccepts = context.coordinator.documentGate.acceptsEdits(for: fileURL.standardizedFileURL.path)
        textView.isEditable = isEditable && gateAccepts

        let uiSig = uiOptionsSignature
        if context.coordinator.loadedUIOptionsSignature != uiSig {
            applyAppearance(to: textView)
            context.coordinator.loadedUIOptionsSignature = uiSig
        }

        let signature = "\(preferences.themeSignature)|\(preferences.fontName)|\(Int(preferences.fontSize * 2))"
        let fileChanged = context.coordinator.loadedFileURL != fileURL
        let languageChanged = context.coordinator.loadedLanguage != language
        let themeChanged = context.coordinator.loadedAppearanceSignature != signature
        // Capture incoming source changes before executing any pending editor action.
        // Checking afterwards can mistake the action's own edit for stale external text.
        var incomingTextChanged = text != context.coordinator.lastKnownText && textView.text != text

        if !isEditable {
            context.coordinator.pendingCompletionRequest = nil
            context.coordinator.pendingToggleComment = false
            if context.coordinator.pendingQuickAction?.isMutating == true {
                context.coordinator.pendingQuickAction = nil
            }
        }

        // 1. Apply Autocomplete / Format-on-Save Replacement cleanly via Runestone's Undo-safe replace(_:withText:)
        // If a completionRequest matches the incoming text (e.g. Format-on-Save), apply it via replace()
        // so Undo history is preserved instead of rebuilding TextViewState from scratch.
        var appliedMatchingCompletion = false
        if !fileChanged,
           let comp = completionRequest,
           comp.token > context.coordinator.lastCompletionToken {
            if !isEditable {
                context.coordinator.lastCompletionToken = comp.token
                Coordinator.consumedTokens.markCompletion(comp.token)
                context.coordinator.pendingCompletionRequest = nil
            } else if !incomingTextChanged || comp.replacement == text {
                context.coordinator.lastCompletionToken = comp.token
                Coordinator.consumedTokens.markCompletion(comp.token)
                if gateAccepts {
                    if comp.range.location == 0 && comp.replacement == textView.text {
                        if let cursorOffset = comp.cursorOffset {
                            let updatedLen = (textView.text as NSString).length
                            let targetCursor = min(max(0, cursorOffset), updatedLen)
                            textView.selectedRange = NSRange(location: targetCursor, length: 0)
                        }
                        appliedMatchingCompletion = incomingTextChanged
                    } else {
                        let totalLen = (textView.text as NSString).length
                        let safeLoc = min(max(0, comp.range.location), totalLen)
                        let safeLen = min(max(0, comp.range.length), totalLen - safeLoc)
                        context.coordinator.isInternalEdit = true
                        textView.replace(NSRange(location: safeLoc, length: safeLen), withText: comp.replacement)
                        if let cursorOffset = comp.cursorOffset {
                            let updatedLen = (textView.text as NSString).length
                            let targetCursor = min(max(0, safeLoc + cursorOffset), updatedLen)
                            textView.selectedRange = NSRange(location: targetCursor, length: 0)
                        }
                        context.coordinator.ghostView?.isHidden = true
                        context.coordinator.lastKnownText = textView.text
                        if !incomingTextChanged {
                            onTextChange(textView.text, textView.selectedRange)
                        } else {
                            appliedMatchingCompletion = true
                            incomingTextChanged = (text != context.coordinator.lastKnownText && textView.text != text)
                        }
                        DispatchQueue.main.async {
                            context.coordinator.isInternalEdit = false
                        }
                    }
                } else {
                    context.coordinator.pendingCompletionRequest = comp
                    appliedMatchingCompletion = incomingTextChanged
                }
            }
        }

        let stateReady = isEditable && !incomingTextChanged && gateAccepts
        if fileChanged || (incomingTextChanged && !appliedMatchingCompletion) {
            let skippedComp = completionRequest?.token ?? 0
            let skippedQuick = quickActionRequest?.token ?? 0
            context.coordinator.lastCompletionToken = max(context.coordinator.lastCompletionToken, skippedComp)
            context.coordinator.lastQuickActionToken = max(context.coordinator.lastQuickActionToken, skippedQuick)
            context.coordinator.lastToggleCommentToken = max(context.coordinator.lastToggleCommentToken, toggleCommentToken)
            Coordinator.consumedTokens.markCompletion(skippedComp)
            Coordinator.consumedTokens.markQuickAction(skippedQuick)
            Coordinator.consumedTokens.markToggleComment(toggleCommentToken)
            context.coordinator.pendingCompletionRequest = nil
            context.coordinator.pendingQuickAction = nil
            context.coordinator.pendingToggleComment = false
        }

        // 2. Toggle Line Comment (Cmd+/ or Command Palette)
        if !fileChanged && !incomingTextChanged,
           toggleCommentToken > context.coordinator.lastToggleCommentToken {
            context.coordinator.lastToggleCommentToken = toggleCommentToken
            Coordinator.consumedTokens.markToggleComment(toggleCommentToken)
            if !isEditable {
                context.coordinator.pendingToggleComment = false
            } else if stateReady {
                if ProCodingAccessoryBar.performToggleComment(in: textView, language: language) {
                    context.coordinator.isInternalEdit = true
                    context.coordinator.ghostView?.isHidden = true
                    context.coordinator.lastKnownText = textView.text
                    onTextChange(textView.text, textView.selectedRange)
                    DispatchQueue.main.async {
                        context.coordinator.isInternalEdit = false
                    }
                }
            } else {
                context.coordinator.pendingToggleComment = true
            }
        }

        // 2.5 Quick Action (Undo / Redo / Copy / Paste / Cut / Line / Comment / Move Line / Arrows)
        if !fileChanged && !incomingTextChanged,
           let action = quickActionRequest,
           action.token > context.coordinator.lastQuickActionToken {
            context.coordinator.lastQuickActionToken = action.token
            Coordinator.consumedTokens.markQuickAction(action.token)
            if action.kind.isMutating && !isEditable {
                context.coordinator.pendingQuickAction = nil
            } else {
                let canExecuteNow = action.kind.isMutating ? stateReady : (!incomingTextChanged && gateAccepts)
                if canExecuteNow {
                    let mutated = ProCodingAccessoryBar.performAction(action.kind, on: textView, language: language)
                    if mutated {
                        context.coordinator.isInternalEdit = true
                        context.coordinator.ghostView?.isHidden = true
                        context.coordinator.lastKnownText = textView.text
                        onTextChange(textView.text, textView.selectedRange)
                        DispatchQueue.main.async {
                            context.coordinator.isInternalEdit = false
                        }
                    }
                } else {
                    context.coordinator.pendingQuickAction = action.kind
                }
            }
        }

        let externalTextChanged = incomingTextChanged
        let willReloadState = fileChanged || languageChanged || externalTextChanged

        if willReloadState {
            let preservedRange = textView.selectedRange
            if fileChanged {
                context.coordinator.pendingJumpLine = nil
                context.coordinator.pendingSelectRange = nil
                context.coordinator.pendingCompletionRequest = nil
                context.coordinator.pendingQuickAction = nil
                context.coordinator.pendingToggleComment = false
            }
            context.coordinator.loadState(
                into: textView,
                fileURL: fileURL,
                code: text,
                language: language,
                theme: preferences.makeRunestoneTheme(),
                restoreSelection: fileChanged ? initialSelection : preservedRange
            )
            context.coordinator.loadedAppearanceSignature = signature
        } else if themeChanged {
            textView.theme = preferences.makeRunestoneTheme()
            context.coordinator.loadedAppearanceSignature = signature
        }

        // 3. Apply Inline Error / Warning & Find Highlighted Ranges
        if textView.highlightedRanges != highlightedRanges {
            let docLen = (textView.text as NSString).length
            let clamped = highlightedRanges.compactMap { hr -> HighlightedRange? in
                guard hr.range.location >= 0, hr.range.location + hr.range.length <= docLen, hr.range.length > 0 else {
                    return nil
                }
                return hr
            }
            if textView.highlightedRanges != clamped {
                textView.highlightedRanges = clamped
            }
        }

        // 4. Jump to Line (Outline / Problems / Breadcrumb / Go to Line)
        if let jump = jumpRequest, jump.token > context.coordinator.lastJumpToken {
            context.coordinator.lastJumpToken = jump.token
            Coordinator.consumedTokens.markJump(jump.token)
            if willReloadState || !gateAccepts {
                context.coordinator.pendingJumpLine = jump.line
                context.coordinator.pendingSelectRange = nil
            } else {
                let zeroBased = max(0, jump.line - 1)
                _ = textView.goToLine(zeroBased, select: .line)
                if !textView.isFirstResponder {
                    textView.becomeFirstResponder()
                }
            }
        }

        // 4.5 Select & Scroll to Find Match Range
        if let selReq = selectRangeRequest, selReq.token > context.coordinator.lastSelectRangeToken {
            context.coordinator.lastSelectRangeToken = selReq.token
            Coordinator.consumedTokens.markSelectRange(selReq.token)
            if willReloadState || !gateAccepts {
                context.coordinator.pendingSelectRange = selReq.range
                context.coordinator.pendingJumpLine = nil
            } else {
                let docLen = (textView.text as NSString).length
                let safeLoc = min(max(0, selReq.range.location), docLen)
                let safeLen = min(max(0, selReq.range.length), docLen - safeLoc)
                let safeRange = NSRange(location: safeLoc, length: safeLen)
                textView.selectedRange = safeRange
                textView.scrollRangeToVisible(safeRange)
            }
        }

        // 5. VS Code Dimmed Inline Ghost Text Overlay + Tab Button Glow
        context.coordinator.updateGhostOverlay(in: textView)
    }

    private func applyAppearance(to textView: TextView) {
        let palette = preferences.activePalette
        textView.backgroundColor = UIColor(hexString: palette.editorBackground)
        textView.insertionPointColor = UIColor(hexString: palette.accent)
        textView.selectionBarColor = UIColor(hexString: palette.accent)
        textView.selectionHighlightColor = UIColor(hexString: palette.selectionBackground).withAlphaComponent(0.55)
        textView.keyboardAppearance = palette.isDark ? .dark : .light
        textView.showLineNumbers = preferences.showLineNumbers
        textView.isLineWrappingEnabled = preferences.wordWrap
        textView.isCodeFoldingEnabled = preferences.enableCodeFolding
        textView.showSpaces = preferences.showInvisibleCharacters
        textView.showTabs = preferences.showInvisibleCharacters
        textView.lineHeightMultiplier = CGFloat(preferences.lineHeightMultiplier)
        if language == .go || language == .makefile {
            textView.indentStrategy = .tab(length: preferences.tabWidth)
        } else {
            textView.indentStrategy = .space(length: preferences.tabWidth)
        }
    }

    public final class Coordinator: NSObject, TextViewDelegate {
        final class ConsumedTokenTracker: @unchecked Sendable {
            private let lock = NSLock()
            private var completion: Int = 0
            private var jump: Int = 0
            private var selectRange: Int = 0
            private var toggleComment: Int = 0
            private var quickAction: Int = 0

            func snapshot() -> (completion: Int, jump: Int, selectRange: Int, toggleComment: Int, quickAction: Int) {
                lock.lock()
                defer { lock.unlock() }
                return (completion, jump, selectRange, toggleComment, quickAction)
            }

            func markCompletion(_ token: Int) {
                lock.lock()
                if token > completion { completion = token }
                lock.unlock()
            }

            func markJump(_ token: Int) {
                lock.lock()
                if token > jump { jump = token }
                lock.unlock()
            }

            func markSelectRange(_ token: Int) {
                lock.lock()
                if token > selectRange { selectRange = token }
                lock.unlock()
            }

            func markToggleComment(_ token: Int) {
                lock.lock()
                if token > toggleComment { toggleComment = token }
                lock.unlock()
            }

            func markQuickAction(_ token: Int) {
                lock.lock()
                if token > quickAction { quickAction = token }
                lock.unlock()
            }
        }

        static let consumedTokens = ConsumedTokenTracker()

        var parent: RunestoneEditorView
        weak var ghostView: GhostCompletionOverlayView?
        weak var codingBar: ProCodingAccessoryBar?
        var loadedFileURL: URL?
        var loadedLanguage: CodeLanguage?
        var loadedAppearanceSignature: String = ""
        var loadedUIOptionsSignature: String = ""
        var lastKnownText: String = ""
        var documentGate = EditorDocumentGate()
        var isInternalEdit: Bool = false
        var lastCompletionToken: Int = 0
        var lastJumpToken: Int = 0
        var lastSelectRangeToken: Int = 0
        var lastToggleCommentToken: Int = 0
        var lastQuickActionToken: Int = 0
        var pendingJumpLine: Int? = nil
        var pendingSelectRange: NSRange? = nil
        var pendingCompletionRequest: CompletionReplacementRequest? = nil
        var pendingQuickAction: EditorQuickActionKind? = nil
        var pendingToggleComment: Bool = false
        var isAcceptingGhostSuggestion: Bool = false
        var ghostAnchorSelection: NSRange? = nil
        var lastDisplayedGhostText: String? = nil
        private var pinchStartFontSize: CGFloat = 14.0

        var hasActiveInlineGhostSuggestion: Bool {
            guard parent.preferences.enableInlineGhostText,
                  let text = parent.ghostSuggestion,
                  !text.isEmpty else {
                return false
            }
            return true
        }

        @MainActor
        func acceptActiveInlineGhostSuggestion() -> Bool {
            guard parent.isEditable,
                  documentGate.acceptsEdits(for: parent.fileURL.standardizedFileURL.path),
                  hasActiveInlineGhostSuggestion,
                  let accept = parent.onAcceptGhostSuggestion else {
                return false
            }
            isAcceptingGhostSuggestion = true
            parent.ghostSuggestion = nil
            ghostView?.isHidden = true
            codingBar?.hasActiveGhostSuggestion = false
            lastDisplayedGhostText = nil
            ghostAnchorSelection = nil
            accept()
            DispatchQueue.main.async { [weak self] in
                self?.isAcceptingGhostSuggestion = false
            }
            return true
        }

        @MainActor
        func dismissActiveInlineGhostSuggestion() {
            guard !isAcceptingGhostSuggestion else { return }
            let wasActive = hasActiveInlineGhostSuggestion || lastDisplayedGhostText != nil
            parent.ghostSuggestion = nil
            ghostView?.isHidden = true
            codingBar?.hasActiveGhostSuggestion = false
            lastDisplayedGhostText = nil
            ghostAnchorSelection = nil
            if wasActive {
                parent.onDismissGhostSuggestion?()
            }
        }

        private func formatInlineGhostPreview(_ raw: String) -> String {
            let normalized = raw
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let rawLines = normalized.components(separatedBy: "\n")
            var clipped = Array(rawLines.prefix(3))
            while clipped.count > 1, clipped.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                clipped.removeLast()
            }
            var joined = clipped.joined(separator: "\n")
            if rawLines.count > 3 {
                joined += "…"
            }
            return joined
        }

        private func resolveEditorBaseFont() -> UIFont {
            if parent.preferences.fontName == "System Mono" {
                return UIFont.monospacedSystemFont(ofSize: parent.preferences.fontSize, weight: .regular)
            }
            return UIFont(name: parent.preferences.fontName, size: parent.preferences.fontSize)
                ?? UIFont.monospacedSystemFont(ofSize: parent.preferences.fontSize, weight: .regular)
        }

        init(parent: RunestoneEditorView) {
            self.parent = parent
            let snap = Self.consumedTokens.snapshot()
            self.lastToggleCommentToken = snap.toggleComment
            self.lastCompletionToken = snap.completion
            self.lastJumpToken = snap.jump
            self.lastSelectRangeToken = snap.selectRange
            self.lastQuickActionToken = snap.quickAction
        }

        @MainActor
        func updateGhostOverlay(in textView: TextView) {
            guard let ghostView else { return }
            let palette = parent.preferences.activePalette
            let baseFont = resolveEditorBaseFont()

            // Priority 1: Inline AI / String Ghost Text Suggestion
            if hasActiveInlineGhostSuggestion, let rawGhost = parent.ghostSuggestion {
                let canDisplay = textView.selectedRange.length == 0
                codingBar?.hasActiveGhostSuggestion = canDisplay
                codingBar?.setHasActiveCompletion(false)

                guard canDisplay else {
                    ghostView.isHidden = true
                    return
                }

                let preview = formatInlineGhostPreview(rawGhost)
                guard !preview.isEmpty else {
                    codingBar?.hasActiveGhostSuggestion = false
                    ghostView.isHidden = true
                    return
                }

                let cursor = textView.selectedRange.location
                guard let caretPos = textView.selectedTextRange?.end
                        ?? textView.position(from: textView.beginningOfDocument, offset: cursor) else {
                    ghostView.isHidden = true
                    return
                }

                let caret = textView.caretRect(for: caretPos)
                guard !caret.isNull, !caret.isInfinite, caret.height > 4 else {
                    ghostView.isHidden = true
                    return
                }

                if lastDisplayedGhostText != rawGhost {
                    lastDisplayedGhostText = rawGhost
                    ghostAnchorSelection = textView.selectedRange
                }

                ghostView.configure(
                    text: preview,
                    font: baseFont,
                    palette: palette,
                    badgeTitle: "Tab ↵",
                    maxLines: 3,
                    textAlpha: 0.42
                )

                let visibleRect = textView.bounds
                let lineHeight = max(caret.height, ceil(baseFont.lineHeight))
                let leadingMargin: CGFloat = 8
                let trailingMargin: CGFloat = 8
                let originX = caret.maxX + 2
                let rightSpace = (visibleRect.maxX - trailingMargin) - originX

                if rightSpace >= 68 {
                    let size = ghostView.measuredSize(maxWidth: rightSpace, lineHeight: lineHeight)
                    let clampedX = min(
                        max(visibleRect.minX + leadingMargin, originX),
                        max(visibleRect.minX + leadingMargin, visibleRect.maxX - trailingMargin - size.width)
                    )
                    let maxY = max(visibleRect.minY + 4, visibleRect.maxY - size.height - 6)
                    let clampedY = min(max(visibleRect.minY + 4, caret.minY), maxY)
                    ghostView.frame = CGRect(x: clampedX, y: clampedY, width: size.width, height: size.height)
                } else {
                    let maxW = max(68, visibleRect.width - leadingMargin - trailingMargin - 8)
                    let size = ghostView.measuredSize(maxWidth: maxW, lineHeight: lineHeight)
                    let clampedX = visibleRect.minX + leadingMargin + 4
                    let maxY = max(visibleRect.minY + 4, visibleRect.maxY - size.height - 6)
                    let clampedY = min(max(visibleRect.minY + 4, caret.maxY + 2), maxY)
                    ghostView.frame = CGRect(x: clampedX, y: clampedY, width: min(size.width, maxW), height: size.height)
                }

                ghostView.isHidden = false
                textView.bringSubviewToFront(ghostView)
                return
            }

            // Priority 2: Local IntelliSense CompletionCandidate Ghost Preview
            codingBar?.hasActiveGhostSuggestion = false
            lastDisplayedGhostText = nil
            ghostAnchorSelection = nil

            let hasCompletionSuggestion = parent.preferences.enableCodeCompletion && parent.completionGhostSuggestion != nil
            codingBar?.setHasActiveCompletion(hasCompletionSuggestion)

            guard parent.preferences.enableCodeCompletion,
                  let candidate = parent.completionGhostSuggestion,
                  textView.selectedRange.length == 0 else {
                ghostView.isHidden = true
                return
            }

            let cursor = textView.selectedRange.location
            guard let preview = CodeIntelligenceService.ghostPreviewText(
                for: candidate,
                in: textView.text,
                cursor: cursor
            ) else {
                ghostView.isHidden = true
                return
            }

            guard let caretPos = textView.selectedTextRange?.end
                    ?? textView.position(from: textView.beginningOfDocument, offset: cursor) else {
                ghostView.isHidden = true
                return
            }

            let caret = textView.caretRect(for: caretPos)
            guard !caret.isNull, !caret.isInfinite, caret.height > 4 else {
                ghostView.isHidden = true
                return
            }

            let ghostFont: UIFont
            if let italicDesc = baseFont.fontDescriptor.withSymbolicTraits(.traitItalic) {
                ghostFont = UIFont(descriptor: italicDesc, size: parent.preferences.fontSize)
            } else {
                ghostFont = baseFont
            }

            ghostView.configure(
                text: preview,
                font: ghostFont,
                palette: palette,
                badgeTitle: "Tab ↵",
                maxLines: 1,
                textAlpha: 0.42
            )

            let originX = caret.maxX + 1
            let visibleMaxX = textView.bounds.maxX - 8
            let availableWidth = visibleMaxX - originX
            guard availableWidth >= 60 else {
                ghostView.isHidden = true
                return
            }

            let size = ghostView.measuredSize(maxWidth: availableWidth, lineHeight: caret.height)
            let clampedX = min(max(textView.bounds.minX + 6, originX), max(textView.bounds.minX + 6, visibleMaxX - size.width))
            let maxY = max(textView.bounds.minY + 4, textView.bounds.maxY - size.height - 6)
            let clampedY = min(max(textView.bounds.minY + 4, caret.minY), maxY)
            ghostView.frame = CGRect(x: clampedX, y: clampedY, width: size.width, height: size.height)
            ghostView.isHidden = false
            textView.bringSubviewToFront(ghostView)
        }

        func loadState(
            into textView: TextView,
            fileURL: URL,
            code: String,
            language: CodeLanguage,
            theme: IDERunestoneTheme,
            restoreSelection: NSRange? = nil
        ) {
            self.loadedFileURL = fileURL
            self.loadedLanguage = language
            self.lastKnownText = code
            let generation = documentGate.begin(fileURL.standardizedFileURL.path)
            textView.isEditable = false
            let tsLanguage = language.treeSitterLanguage
            DispatchQueue.global(qos: .userInitiated).async {
                let state: TextViewState
                if let tsLanguage {
                    state = TextViewState(text: code, theme: theme, language: tsLanguage)
                } else {
                    state = TextViewState(text: code, theme: theme)
                }
                DispatchQueue.main.async { [weak self, weak textView] in
                    guard let self,
                          let textView,
                          self.documentGate.isCurrent(generation, path: fileURL.standardizedFileURL.path),
                          self.loadedFileURL == fileURL,
                          self.loadedLanguage == language,
                          self.lastKnownText == code else { return }
                    self.isInternalEdit = true
                    textView.setState(state)
                    var docLen = (textView.text as NSString).length
                    if let jumpLine = self.pendingJumpLine {
                        self.pendingJumpLine = nil
                        _ = textView.goToLine(max(0, jumpLine - 1), select: .line)
                        if !textView.isFirstResponder {
                            textView.becomeFirstResponder()
                        }
                    } else if let pendingSel = self.pendingSelectRange {
                        self.pendingSelectRange = nil
                        let safeLoc = min(max(0, pendingSel.location), docLen)
                        let safeLen = min(max(0, pendingSel.length), docLen - safeLoc)
                        let safeRange = NSRange(location: safeLoc, length: safeLen)
                        textView.selectedRange = safeRange
                        textView.scrollRangeToVisible(safeRange)
                    } else if let sel = restoreSelection {
                        let safeLoc = min(max(0, sel.location), docLen)
                        let safeLen = min(max(0, sel.length), docLen - safeLoc)
                        let safeRange = NSRange(location: safeLoc, length: safeLen)
                        textView.selectedRange = safeRange
                        if safeRange.location > 0 {
                            textView.scrollRangeToVisible(safeRange)
                        }
                    }
                    _ = self.documentGate.commit(generation, path: fileURL.standardizedFileURL.path)
                    textView.isEditable = self.parent.isEditable

                    if self.parent.isEditable {
                        if let pendingComp = self.pendingCompletionRequest {
                            self.pendingCompletionRequest = nil
                            if pendingComp.range.location == 0 && pendingComp.replacement == textView.text {
                                if let cursorOffset = pendingComp.cursorOffset {
                                    let targetCursor = min(max(0, cursorOffset), docLen)
                                    textView.selectedRange = NSRange(location: targetCursor, length: 0)
                                }
                            } else {
                                let safeLoc = min(max(0, pendingComp.range.location), docLen)
                                let safeLen = min(max(0, pendingComp.range.length), docLen - safeLoc)
                                textView.replace(NSRange(location: safeLoc, length: safeLen), withText: pendingComp.replacement)
                                let updatedLen = (textView.text as NSString).length
                                if let cursorOffset = pendingComp.cursorOffset {
                                    let targetCursor = min(max(0, safeLoc + cursorOffset), updatedLen)
                                    textView.selectedRange = NSRange(location: targetCursor, length: 0)
                                }
                                docLen = updatedLen
                                self.ghostView?.isHidden = true
                                self.lastKnownText = textView.text
                                self.parent.onTextChange(textView.text, textView.selectedRange)
                            }
                        }
                        if self.pendingToggleComment {
                            self.pendingToggleComment = false
                            let toggled = MainActor.assumeIsolated {
                                ProCodingAccessoryBar.performToggleComment(in: textView, language: language)
                            }
                            if toggled {
                                docLen = (textView.text as NSString).length
                                self.ghostView?.isHidden = true
                                self.lastKnownText = textView.text
                                self.parent.onTextChange(textView.text, textView.selectedRange)
                            }
                        }
                        if let pendingAction = self.pendingQuickAction {
                            self.pendingQuickAction = nil
                            let performed = MainActor.assumeIsolated {
                                ProCodingAccessoryBar.performAction(pendingAction, on: textView, language: language)
                            }
                            if performed {
                                docLen = (textView.text as NSString).length
                                self.ghostView?.isHidden = true
                                self.lastKnownText = textView.text
                                self.parent.onTextChange(textView.text, textView.selectedRange)
                            }
                        }
                    } else {
                        self.pendingCompletionRequest = nil
                        self.pendingToggleComment = false
                        if let pendingAction = self.pendingQuickAction, !pendingAction.isMutating {
                            self.pendingQuickAction = nil
                            MainActor.assumeIsolated {
                                _ = ProCodingAccessoryBar.performAction(pendingAction, on: textView, language: language)
                            }
                        } else {
                            self.pendingQuickAction = nil
                        }
                    }

                    self.isInternalEdit = false
                    textView.highlightedRanges = self.parent.highlightedRanges.filter {
                        $0.range.location >= 0 && $0.range.location + $0.range.length <= docLen && $0.range.length > 0
                    }
                    MainActor.assumeIsolated {
                        self.updateGhostOverlay(in: textView)
                    }
                }
            }
        }

        public func textView(_ textView: TextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard parent.isEditable, documentGate.acceptsEdits(for: parent.fileURL.standardizedFileURL.path) else { return false }
            // 1. Hardware Keyboard Tab accepts active Inline Ghost Text or IntelliSense suggestion immediately
            if text == "\t" {
                let acceptedInline = MainActor.assumeIsolated {
                    self.acceptActiveInlineGhostSuggestion()
                }
                if acceptedInline {
                    return false
                }
                if parent.onAcceptPrimaryCompletion() {
                    return false
                }
            }

            // 2. VS Code Smart Auto-Indent on Return (Enter)
            if text == "\n", parent.preferences.autoIndentOnReturn {
                let ns = textView.text as NSString
                let safeLoc = min(max(0, range.location), ns.length)
                let safeEnd = min(max(safeLoc, range.location + range.length), ns.length)

                let lineRange = ns.lineRange(for: NSRange(location: safeLoc, length: 0))
                let lineBeforeCursor = ns.substring(with: NSRange(location: lineRange.location, length: safeLoc - lineRange.location))
                let leadingIndent = String(lineBeforeCursor.prefix(while: { $0 == " " || $0 == "\t" }))

                let indentUnit: String
                if parent.language == .go || parent.language == .makefile {
                    indentUnit = "\t"
                } else if parent.language == .python || parent.language == .nim {
                    indentUnit = "    "
                } else {
                    indentUnit = String(repeating: " ", count: max(parent.preferences.tabWidth, 2))
                }

                let prevChar: String = safeLoc > 0 ? ns.substring(with: NSRange(location: safeLoc - 1, length: 1)) : ""
                let nextChar: String = safeEnd < ns.length ? ns.substring(with: NSRange(location: safeEnd, length: 1)) : ""

                // Case A: Cursor sits right between {|} or (|) or [|] -> expand block with cursor indented inside!
                let isBracketPair = (prevChar == "{" && nextChar == "}")
                    || (prevChar == "(" && nextChar == ")")
                    || (prevChar == "[" && nextChar == "]")

                if isBracketPair {
                    let innerLine = "\n\(leadingIndent)\(indentUnit)"
                    let fullInsert = "\(innerLine)\n\(leadingIndent)"
                    isInternalEdit = true
                    MainActor.assumeIsolated {
                        self.dismissActiveInlineGhostSuggestion()
                    }
                    textView.replace(NSRange(location: safeLoc, length: safeEnd - safeLoc), withText: fullInsert)
                    let cursorTarget = safeLoc + (innerLine as NSString).length
                    textView.selectedRange = NSRange(location: min(cursorTarget, (textView.text as NSString).length), length: 0)
                    lastKnownText = textView.text
                    parent.onTextChange(textView.text, textView.selectedRange)
                    DispatchQueue.main.async { [weak self] in self?.isInternalEdit = false }
                    return false
                }

                // Case B: Line before cursor ends with block opener ({, (, [, or : in Python/YAML/C++/Ruby/Lua/Elixir)
                let trimmedBefore = lineBeforeCursor.trimmingCharacters(in: .whitespaces)
                let colonBlockLangs: Set<CodeLanguage> = [.python, .nim, .yaml, .c, .cpp, .objectiveC, .swift, .javascript, .typescript]
                let opensIndent = trimmedBefore.hasSuffix("{")
                    || trimmedBefore.hasSuffix("(")
                    || trimmedBefore.hasSuffix("[")
                    || (trimmedBefore.hasSuffix(":") && colonBlockLangs.contains(parent.language))
                    || ((parent.language == .ruby || parent.language == .elixir || parent.language == .lua) &&
                        (trimmedBefore.hasSuffix(" do") || trimmedBefore.hasSuffix(" then") || trimmedBefore.hasPrefix("def ")))

                if opensIndent {
                    let insert = "\n\(leadingIndent)\(indentUnit)"
                    isInternalEdit = true
                    MainActor.assumeIsolated {
                        self.dismissActiveInlineGhostSuggestion()
                    }
                    textView.replace(NSRange(location: safeLoc, length: safeEnd - safeLoc), withText: insert)
                    lastKnownText = textView.text
                    parent.onTextChange(textView.text, textView.selectedRange)
                    DispatchQueue.main.async { [weak self] in self?.isInternalEdit = false }
                    return false
                }

                // Case C: Preserve current line's indentation
                if !leadingIndent.isEmpty {
                    let insert = "\n\(leadingIndent)"
                    isInternalEdit = true
                    MainActor.assumeIsolated {
                        self.dismissActiveInlineGhostSuggestion()
                    }
                    textView.replace(NSRange(location: safeLoc, length: safeEnd - safeLoc), withText: insert)
                    lastKnownText = textView.text
                    parent.onTextChange(textView.text, textView.selectedRange)
                    DispatchQueue.main.async { [weak self] in self?.isInternalEdit = false }
                    return false
                }
            }

            return true
        }

        public func textViewDidBeginEditing(_ textView: TextView) {
            parent.onEditingChanged?(true)
        }

        public func textViewDidEndEditing(_ textView: TextView) {
            parent.onEditingChanged?(false)
        }

        public func textViewDidChange(_ textView: TextView) {
            guard documentGate.acceptsEdits(for: parent.fileURL.standardizedFileURL.path) else { return }
            isInternalEdit = true
            lastKnownText = textView.text
            MainActor.assumeIsolated {
                if !self.isAcceptingGhostSuggestion {
                    self.dismissActiveInlineGhostSuggestion()
                }
            }
            parent.onTextChange(textView.text, textView.selectedRange)
            MainActor.assumeIsolated {
                self.updateGhostOverlay(in: textView)
            }
            DispatchQueue.main.async { [weak self] in
                self?.isInternalEdit = false
            }
        }

        public func textViewDidChangeSelection(_ textView: TextView) {
            guard documentGate.acceptsEdits(for: parent.fileURL.standardizedFileURL.path) else { return }
            parent.onSelectionChange(textView.selectedRange)
            MainActor.assumeIsolated {
                if !self.isInternalEdit && !self.isAcceptingGhostSuggestion && self.hasActiveInlineGhostSuggestion {
                    let movedSignificantly: Bool = {
                        if textView.selectedRange.length > 0 { return true }
                        guard let anchor = self.ghostAnchorSelection else { return false }
                        return abs(textView.selectedRange.location - anchor.location) > 0
                    }()
                    if movedSignificantly {
                        self.dismissActiveInlineGhostSuggestion()
                        return
                    }
                }
                self.updateGhostOverlay(in: textView)
            }
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began:
                pinchStartFontSize = parent.preferences.fontSize
            case .changed:
                let updated = round(pinchStartFontSize * gesture.scale * 2.0) / 2.0
                let clamped = min(max(updated, 10.0), 28.0)
                if abs(parent.preferences.fontSize - clamped) >= 0.5 {
                    parent.preferences.fontSize = clamped
                }
            default:
                break
            }
        }
    }
}

@MainActor
final class GhostCompletionOverlayView: UIView {
    var onTapAccept: (() -> Void)?

    private let ghostLabel: UILabel = {
        let lbl = UILabel()
        lbl.numberOfLines = 3
        lbl.lineBreakMode = .byTruncatingTail
        lbl.isUserInteractionEnabled = false
        lbl.backgroundColor = .clear
        return lbl
    }()

    private let acceptChipButton: UIButton = {
        let btn = UIButton(type: .system)
        btn.setTitle("Tab ↵", for: .normal)
        btn.titleLabel?.font = UIFont.monospacedSystemFont(ofSize: 9.5, weight: .bold)
        btn.layer.cornerRadius = 4.5
        btn.layer.borderWidth = 0.75
        btn.layer.masksToBounds = true
        return btn
    }()

    private var cachedLineHeight: CGFloat = 18

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false
        addSubview(ghostLabel)
        addSubview(acceptChipButton)
        acceptChipButton.addAction(UIAction { [weak self] _ in
            self?.onTapAccept?()
        }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Pass all touches over the translucent ghost text straight through to the editor;
    /// only intercept taps directly on the compact "Tab ↵" accept chip.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01 else { return nil }
        let chipPoint = convert(point, to: acceptChipButton)
        if !acceptChipButton.isHidden && acceptChipButton.bounds.insetBy(dx: -4, dy: -4).contains(chipPoint) {
            return acceptChipButton
        }
        return nil
    }

    func configure(
        text: String,
        font: UIFont,
        palette: IDEColorPalette,
        badgeTitle: String = "Tab ↵",
        maxLines: Int = 3,
        textAlpha: CGFloat = 0.42
    ) {
        let fg = UIColor(hexString: palette.foreground)
        let accent = UIColor(hexString: palette.accent)
        let bg = UIColor(hexString: palette.editorBackground)

        ghostLabel.font = font
        ghostLabel.numberOfLines = max(1, maxLines)
        ghostLabel.textColor = fg.withAlphaComponent(textAlpha)
        ghostLabel.text = text

        acceptChipButton.setTitle(badgeTitle, for: .normal)
        acceptChipButton.setTitleColor(accent, for: .normal)
        acceptChipButton.tintColor = accent
        acceptChipButton.backgroundColor = bg.withAlphaComponent(0.92)
        acceptChipButton.layer.borderColor = accent.withAlphaComponent(0.55).cgColor
    }

    func measuredSize(maxWidth: CGFloat, lineHeight: CGFloat) -> CGSize {
        cachedLineHeight = max(14, lineHeight)
        let chipWidth: CGFloat = 42
        let gap: CGFloat = 6
        let hPad: CGFloat = 2
        let maxLabelWidth = max(24, maxWidth - chipWidth - gap - hPad * 2)
        let maxHeight = cachedLineHeight * CGFloat(max(1, ghostLabel.numberOfLines)) + 4
        let textSize = ghostLabel.sizeThatFits(CGSize(width: maxLabelWidth, height: maxHeight))
        let w = min(maxWidth, ceil(textSize.width) + chipWidth + gap + hPad * 2)
        let h = max(ceil(textSize.height), cachedLineHeight)
        return CGSize(width: w, height: h)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let hPad: CGFloat = 2
        let chipWidth: CGFloat = 42
        let chipHeight: CGFloat = min(17, max(14, cachedLineHeight - 2))
        let gap: CGFloat = 6
        let labelW = max(0, bounds.width - chipWidth - gap - hPad * 2)
        ghostLabel.frame = CGRect(x: hPad, y: 0, width: labelW, height: bounds.height)
        let chipY = max(0, (min(bounds.height, cachedLineHeight) - chipHeight) / 2)
        acceptChipButton.frame = CGRect(
            x: hPad + labelW + gap,
            y: chipY,
            width: chipWidth,
            height: chipHeight
        )
    }
}
