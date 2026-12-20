import WorkspaceKit
import SwiftUI
import UIKit
import Runestone

public enum EditorRequestTokenGenerator {
    private final class CounterBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int = 0

        func next() -> Int {
            lock.lock()
            defer { lock.unlock() }
            value &+= 1
            if value <= 0 { value = 1 }
            return value
        }
    }

    private static let counter = CounterBox()

    public static func next() -> Int {
        counter.next()
    }
}

public struct CompletionReplacementRequest: Equatable {
    public let requestID: UUID
    public let token: Int
    public let range: NSRange
    public let replacement: String
    public let cursorOffset: Int?

    public init(
        token: Int = EditorRequestTokenGenerator.next(),
        range: NSRange,
        replacement: String,
        cursorOffset: Int? = nil,
        requestID: UUID = UUID()
    ) {
        self.requestID = requestID
        self.token = token
        self.range = range
        self.replacement = replacement
        self.cursorOffset = cursorOffset
    }
}

public struct JumpToLineRequest: Equatable {
    public let requestID: UUID
    public let token: Int
    public let line: Int // 1-based line number

    public init(
        token: Int = EditorRequestTokenGenerator.next(),
        line: Int,
        requestID: UUID = UUID()
    ) {
        self.requestID = requestID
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
    public let requestID: UUID
    public let token: Int
    public let range: NSRange

    public init(
        token: Int = EditorRequestTokenGenerator.next(),
        range: NSRange,
        requestID: UUID = UUID()
    ) {
        self.requestID = requestID
        self.token = token
        self.range = range
    }
}

public struct EditorQuickActionRequest: Equatable {
    public let requestID: UUID
    public let token: Int
    public let kind: EditorQuickActionKind

    public init(
        token: Int = EditorRequestTokenGenerator.next(),
        kind: EditorQuickActionKind,
        requestID: UUID = UUID()
    ) {
        self.requestID = requestID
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
    public var onFlushPendingEditForFile: ((URL, String, NSRange) -> Void)? = nil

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
        onDismissGhostSuggestion: (() -> Void)? = nil,
        onFlushPendingEditForFile: ((URL, String, NSRange) -> Void)? = nil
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
        self.onFlushPendingEditForFile = onFlushPendingEditForFile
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
        onDismissGhostSuggestion: (() -> Void)? = nil,
        onFlushPendingEditForFile: ((URL, String, NSRange) -> Void)? = nil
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
        self.onFlushPendingEditForFile = onFlushPendingEditForFile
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
            guard let coord,
                  !coord.isInternalEdit,
                  coord.documentGate.acceptsEdits(for: coord.parent.fileURL.standardizedFileURL.path) else { return }
            let previousText = coord.lastKnownText
            let updatedText = tv.text
            let updatedRange = tv.selectedRange
            let didTextChange = (previousText != updatedText)
            coord.isInternalEdit = true
            coord.lastKnownText = updatedText
            MainActor.assumeIsolated {
                coord.dismissActiveInlineGhostSuggestion()
            }
            if didTextChange {
                if coord.isUpdatingUIView {
                    let expectedURL = coord.parent.fileURL
                    coord.recordPendingLocalSync(
                        fileURL: expectedURL,
                        previousText: previousText,
                        updatedText: updatedText,
                        updatedRange: updatedRange
                    )
                    DispatchQueue.main.async { [weak coord] in
                        guard let coord,
                              coord.loadedFileURL == expectedURL,
                              coord.lastKnownText == updatedText else { return }
                        coord.clearPendingLocalSyncIfMatching(fileURL: expectedURL, postEditText: updatedText)
                        coord.parent.onTextChange(updatedText, updatedRange)
                    }
                } else {
                    coord.pendingLocalSync = nil
                    coord.parent.onTextChange(updatedText, updatedRange)
                }
            }
            MainActor.assumeIsolated {
                coord.updateGhostOverlay(in: tv)
            }
            coord.isInternalEdit = false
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
        coord.pinchGesture = pinch

        applyAppearance(to: textView)
        context.coordinator.loadedAppearanceSignature = "\(preferences.themeSignature)|\(preferences.fontName)|\(Int(preferences.fontSize * 2))"
        context.coordinator.loadedUIOptionsSignature = uiOptionsSignature
        context.coordinator.loadState(into: textView, fileURL: fileURL, code: text, language: language, theme: preferences.makeRunestoneTheme(), restoreSelection: initialSelection)
        return textView
    }

    public static func dismantleUIView(_ uiView: TextView, coordinator: Coordinator) {
        uiView.editorDelegate = nil
        uiView.inputAccessoryView = nil
        if let pinch = coordinator.pinchGesture {
            uiView.removeGestureRecognizer(pinch)
            coordinator.pinchGesture = nil
        }
        if let codingBar = coordinator.codingBar {
            codingBar.targetTextView = nil
            codingBar.tabWidthProvider = nil
            codingBar.commentPrefixProvider = nil
            codingBar.languageProvider = nil
            codingBar.onAcceptPrimaryCompletion = nil
            codingBar.onAcceptGhostSuggestion = nil
            codingBar.onTriggerAI = nil
            codingBar.onTriggerFind = nil
            codingBar.onTriggerGoToLine = nil
            codingBar.onTriggerSave = nil
            codingBar.onAfterProgrammaticEdit = nil
            coordinator.codingBar = nil
        }
        if let ghostView = coordinator.ghostView {
            ghostView.onTapAccept = nil
            ghostView.removeFromSuperview()
            coordinator.ghostView = nil
        }
        if let pending = coordinator.pendingLocalSync {
            coordinator.pendingLocalSync = nil
            if let flush = coordinator.parent.onFlushPendingEditForFile {
                Task { @MainActor in
                    flush(pending.fileURL, pending.postEditText, pending.postRange)
                }
            }
        }
        coordinator.documentLoads.cancelAllOperations()
        _ = coordinator.documentGate.begin("__dismantled__")
        coordinator.loadedFileURL = nil
        coordinator.loadedLanguage = nil
        coordinator.pendingJumpLine = nil
        coordinator.pendingSelectRange = nil
        coordinator.pendingCompletionRequest = nil
        coordinator.pendingQuickAction = nil
        coordinator.pendingToggleComment = false
        coordinator.pendingLocalSync = nil
        coordinator.isInternalEdit = false
        coordinator.isUpdatingUIView = false
    }

    private var uiOptionsSignature: String {
        "\(preferences.themeSignature)|\(preferences.showLineNumbers)|\(preferences.wordWrap)|\(preferences.enableCodeFolding)|\(preferences.showInvisibleCharacters)|\(Int(preferences.lineHeightMultiplier * 100))|\(preferences.tabWidth)|\(language.rawValue)"
    }

    public func updateUIView(_ textView: TextView, context: Context) {
        context.coordinator.isUpdatingUIView = true
        defer { context.coordinator.isUpdatingUIView = false }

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

        if fileChanged, let pending = context.coordinator.pendingLocalSync {
            context.coordinator.pendingLocalSync = nil
            DispatchQueue.main.async { [weak coord = context.coordinator] in
                coord?.parent.onFlushPendingEditForFile?(pending.fileURL, pending.postEditText, pending.postRange)
            }
        }

        if let pending = context.coordinator.pendingLocalSync,
           pending.fileURL == fileURL,
           text == pending.postEditText {
            context.coordinator.pendingLocalSync = nil
        }

        let matchesPendingLocalEdit: Bool
        if !fileChanged,
           let pending = context.coordinator.pendingLocalSync,
           pending.fileURL == fileURL,
           text == pending.preEditText,
           textView.text == pending.postEditText {
            matchesPendingLocalEdit = true
        } else {
            matchesPendingLocalEdit = false
        }

        // Capture incoming source changes before executing any pending editor action.
        // Checking afterwards can mistake the action's own edit for stale external text.
        var incomingTextChanged = !matchesPendingLocalEdit
            && text != context.coordinator.lastKnownText
            && textView.text != text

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
           !Coordinator.consumedRequests.hasConsumed(comp.requestID) {
            if !isEditable {
                Coordinator.consumedRequests.markConsumed(comp.requestID)
                context.coordinator.pendingCompletionRequest = nil
            } else if !incomingTextChanged || comp.replacement == text {
                Coordinator.consumedRequests.markConsumed(comp.requestID)
                if gateAccepts {
                    if comp.range.location == 0
                        && comp.range.length == (textView.text as NSString).length
                        && comp.replacement == textView.text {
                        if let cursorOffset = comp.cursorOffset {
                            let updatedLen = (textView.text as NSString).length
                            let targetCursor = min(max(0, cursorOffset), updatedLen)
                            textView.selectedRange = NSRange(location: targetCursor, length: 0)
                        }
                        appliedMatchingCompletion = incomingTextChanged
                    } else {
                        let previousText = textView.text
                        let totalLen = (previousText as NSString).length
                        let safeLoc = min(max(0, comp.range.location), totalLen)
                        let safeLen = min(max(0, comp.range.length), totalLen - safeLoc)
                        context.coordinator.isInternalEdit = true
                        textView.replace(NSRange(location: safeLoc, length: safeLen), withText: comp.replacement)
                        if let cursorOffset = comp.cursorOffset {
                            let updatedLen = (textView.text as NSString).length
                            let targetCursor = EditorTextRange.offset(safeLoc, by: cursorOffset, limit: updatedLen)
                            textView.selectedRange = NSRange(location: targetCursor, length: 0)
                        }
                        context.coordinator.ghostView?.isHidden = true
                        let updatedText = textView.text
                        let updatedRange = textView.selectedRange
                        context.coordinator.lastKnownText = updatedText
                        context.coordinator.isInternalEdit = false
                        if !incomingTextChanged {
                            let expectedURL = fileURL
                            context.coordinator.recordPendingLocalSync(
                                fileURL: expectedURL,
                                previousText: previousText,
                                updatedText: updatedText,
                                updatedRange: updatedRange
                            )
                            DispatchQueue.main.async { [weak coord = context.coordinator] in
                                guard let coord,
                                      coord.loadedFileURL == expectedURL,
                                      coord.lastKnownText == updatedText else { return }
                                coord.clearPendingLocalSyncIfMatching(fileURL: expectedURL, postEditText: updatedText)
                                coord.parent.onTextChange(updatedText, updatedRange)
                            }
                        } else {
                            appliedMatchingCompletion = true
                            incomingTextChanged = (text != context.coordinator.lastKnownText && textView.text != text)
                            if !incomingTextChanged {
                                context.coordinator.pendingLocalSync = nil
                            }
                        }
                    }
                } else if incomingTextChanged {
                    // `willReloadState` below will load `text` (which already equals `comp.replacement`).
                    // Never replay `comp` on top of the freshly loaded text; preserve only cursor placement.
                    context.coordinator.pendingCompletionRequest = nil
                    if let cursorOffset = comp.cursorOffset {
                        context.coordinator.pendingJumpLine = nil
                        context.coordinator.pendingSelectRange = NSRange(location: max(0, cursorOffset), length: 0)
                    }
                    appliedMatchingCompletion = true
                } else {
                    context.coordinator.pendingCompletionRequest = comp
                }
            }
        }

        let stateReady = isEditable && !incomingTextChanged && gateAccepts
        if fileChanged || (incomingTextChanged && !appliedMatchingCompletion) {
            if let skippedComp = completionRequest {
                Coordinator.consumedRequests.markConsumed(skippedComp.requestID)
            }
            if let skippedQuick = quickActionRequest {
                Coordinator.consumedRequests.markConsumed(skippedQuick.requestID)
            }
            if toggleCommentToken > 0 {
                Coordinator.consumedRequests.markToggleCommentConsumed(toggleCommentToken)
            }
            context.coordinator.pendingCompletionRequest = nil
            context.coordinator.pendingQuickAction = nil
            context.coordinator.pendingToggleComment = false
        }

        // 2. Toggle Line Comment (Cmd+/ or Command Palette)
        if !fileChanged && !incomingTextChanged,
           toggleCommentToken > 0,
           !Coordinator.consumedRequests.hasConsumedToggleComment(toggleCommentToken) {
            Coordinator.consumedRequests.markToggleCommentConsumed(toggleCommentToken)
            if !isEditable {
                context.coordinator.pendingToggleComment = false
            } else if stateReady {
                let previousText = textView.text
                context.coordinator.isInternalEdit = true
                let toggled = ProCodingAccessoryBar.performToggleComment(in: textView, language: language)
                if toggled {
                    context.coordinator.ghostView?.isHidden = true
                    let updatedText = textView.text
                    let updatedRange = textView.selectedRange
                    context.coordinator.lastKnownText = updatedText
                    context.coordinator.isInternalEdit = false
                    let expectedURL = fileURL
                    context.coordinator.recordPendingLocalSync(
                        fileURL: expectedURL,
                        previousText: previousText,
                        updatedText: updatedText,
                        updatedRange: updatedRange
                    )
                    DispatchQueue.main.async { [weak coord = context.coordinator] in
                        guard let coord,
                              coord.loadedFileURL == expectedURL,
                              coord.lastKnownText == updatedText else { return }
                        coord.clearPendingLocalSyncIfMatching(fileURL: expectedURL, postEditText: updatedText)
                        coord.parent.onTextChange(updatedText, updatedRange)
                    }
                } else {
                    context.coordinator.isInternalEdit = false
                }
            } else {
                context.coordinator.pendingToggleComment = true
            }
        }

        // 2.5 Quick Action (Undo / Redo / Copy / Paste / Cut / Line / Comment / Move Line / Arrows)
        if !fileChanged && !incomingTextChanged,
           let action = quickActionRequest,
           !Coordinator.consumedRequests.hasConsumed(action.requestID) {
            Coordinator.consumedRequests.markConsumed(action.requestID)
            if action.kind.isMutating && !isEditable {
                context.coordinator.pendingQuickAction = nil
            } else {
                let canExecuteNow = action.kind.isMutating ? stateReady : (!incomingTextChanged && gateAccepts)
                if canExecuteNow {
                    let previousText = textView.text
                    context.coordinator.isInternalEdit = true
                    let mutated = ProCodingAccessoryBar.performAction(action.kind, on: textView, language: language)
                    if mutated {
                        context.coordinator.ghostView?.isHidden = true
                        let updatedText = textView.text
                        let updatedRange = textView.selectedRange
                        context.coordinator.lastKnownText = updatedText
                        context.coordinator.isInternalEdit = false
                        let expectedURL = fileURL
                        context.coordinator.recordPendingLocalSync(
                            fileURL: expectedURL,
                            previousText: previousText,
                            updatedText: updatedText,
                            updatedRange: updatedRange
                        )
                        DispatchQueue.main.async { [weak coord = context.coordinator] in
                            guard let coord,
                                  coord.loadedFileURL == expectedURL,
                                  coord.lastKnownText == updatedText else { return }
                            coord.clearPendingLocalSyncIfMatching(fileURL: expectedURL, postEditText: updatedText)
                            coord.parent.onTextChange(updatedText, updatedRange)
                        }
                    } else {
                        context.coordinator.isInternalEdit = false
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
            let hasLivePendingLocalSync: Bool
            if !fileChanged,
               let pending = context.coordinator.pendingLocalSync,
               pending.fileURL == fileURL,
               text == pending.preEditText,
               textView.text == pending.postEditText {
                hasLivePendingLocalSync = true
            } else {
                hasLivePendingLocalSync = false
            }
            let codeToLoad = hasLivePendingLocalSync ? textView.text : text
            if fileChanged {
                context.coordinator.pendingJumpLine = nil
                context.coordinator.pendingSelectRange = nil
                context.coordinator.pendingCompletionRequest = nil
                context.coordinator.pendingQuickAction = nil
                context.coordinator.pendingToggleComment = false
            } else if externalTextChanged {
                context.coordinator.pendingLocalSync = nil
                context.coordinator.pendingCompletionRequest = nil
            }
            context.coordinator.loadState(
                into: textView,
                fileURL: fileURL,
                code: codeToLoad,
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
                guard EditorTextRange.contains(hr.range, in: docLen), hr.range.length > 0 else {
                    return nil
                }
                return hr
            }
            if textView.highlightedRanges != clamped {
                textView.highlightedRanges = clamped
            }
        }

        // 4. Jump to Line (Outline / Problems / Breadcrumb / Go to Line)
        if let jump = jumpRequest, !Coordinator.consumedRequests.hasConsumed(jump.requestID) {
            Coordinator.consumedRequests.markConsumed(jump.requestID)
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
        if let selReq = selectRangeRequest, !Coordinator.consumedRequests.hasConsumed(selReq.requestID) {
            Coordinator.consumedRequests.markConsumed(selReq.requestID)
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
        final class ConsumedRequestTracker: @unchecked Sendable {
            private let lock = NSLock()
            private let maxEntries = 512
            private var consumedUUIDSet: Set<UUID> = []
            private var consumedUUIDOrder: [UUID] = []
            private var consumedToggleCommentSet: Set<Int> = []
            private var consumedToggleCommentOrder: [Int] = []

            func hasConsumed(_ id: UUID) -> Bool {
                lock.lock()
                defer { lock.unlock() }
                return consumedUUIDSet.contains(id)
            }

            func markConsumed(_ id: UUID) {
                lock.lock()
                defer { lock.unlock() }
                guard !consumedUUIDSet.contains(id) else { return }
                consumedUUIDSet.insert(id)
                consumedUUIDOrder.append(id)
                if consumedUUIDOrder.count > maxEntries {
                    let evicted = consumedUUIDOrder.removeFirst()
                    consumedUUIDSet.remove(evicted)
                }
            }

            func hasConsumedToggleComment(_ token: Int) -> Bool {
                guard token > 0 else { return true }
                lock.lock()
                defer { lock.unlock() }
                return consumedToggleCommentSet.contains(token)
            }

            func markToggleCommentConsumed(_ token: Int) {
                guard token > 0 else { return }
                lock.lock()
                defer { lock.unlock() }
                guard !consumedToggleCommentSet.contains(token) else { return }
                consumedToggleCommentSet.insert(token)
                consumedToggleCommentOrder.append(token)
                if consumedToggleCommentOrder.count > maxEntries {
                    let evicted = consumedToggleCommentOrder.removeFirst()
                    consumedToggleCommentSet.remove(evicted)
                }
            }
        }

        static let consumedRequests = ConsumedRequestTracker()

        var parent: RunestoneEditorView
        weak var ghostView: GhostCompletionOverlayView?
        weak var codingBar: ProCodingAccessoryBar?
        weak var pinchGesture: UIPinchGestureRecognizer?
        var loadedFileURL: URL?
        var loadedLanguage: CodeLanguage?
        var loadedAppearanceSignature: String = ""
        var loadedUIOptionsSignature: String = ""
        var lastKnownText: String = ""
        // One parser per editor. Superseded queued tabs must not allocate syntax trees.
        fileprivate let documentLoads: OperationQueue = {
            let queue = OperationQueue()
            queue.name = "3012.editor.documentLoads"
            queue.qualityOfService = .userInitiated
            queue.maxConcurrentOperationCount = 1
            return queue
        }()
        var documentGate = EditorDocumentGate()
        var isInternalEdit: Bool = false
        var isUpdatingUIView: Bool = false
        var pendingJumpLine: Int? = nil
        var pendingSelectRange: NSRange? = nil
        var pendingCompletionRequest: CompletionReplacementRequest? = nil
        var pendingQuickAction: EditorQuickActionKind? = nil
        var pendingToggleComment: Bool = false
        var pendingLocalSync: (fileURL: URL, preEditText: String, postEditText: String, postRange: NSRange)? = nil
        var isAcceptingGhostSuggestion: Bool = false
        var ghostAnchorSelection: NSRange? = nil
        var lastDisplayedGhostText: String? = nil
        private var pinchStartFontSize: CGFloat = 14.0

        func recordPendingLocalSync(
            fileURL: URL,
            previousText: String,
            updatedText: String,
            updatedRange: NSRange
        ) {
            if let existing = pendingLocalSync, existing.fileURL == fileURL {
                pendingLocalSync = (
                    fileURL: fileURL,
                    preEditText: existing.preEditText,
                    postEditText: updatedText,
                    postRange: updatedRange
                )
            } else {
                pendingLocalSync = (
                    fileURL: fileURL,
                    preEditText: previousText,
                    postEditText: updatedText,
                    postRange: updatedRange
                )
            }
        }

        func clearPendingLocalSyncIfMatching(fileURL: URL, postEditText: String) {
            if let pending = pendingLocalSync,
               pending.fileURL == fileURL,
               pending.postEditText == postEditText {
                pendingLocalSync = nil
            }
        }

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
            documentLoads.cancelAllOperations()
            documentLoads.addOperation { [weak self, weak textView] in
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
                            if pendingComp.range.location == 0
                                && pendingComp.range.length == docLen
                                && pendingComp.replacement == textView.text {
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
                                    let targetCursor = EditorTextRange.offset(safeLoc, by: cursorOffset, limit: updatedLen)
                                    textView.selectedRange = NSRange(location: targetCursor, length: 0)
                                }
                                docLen = updatedLen
                                self.ghostView?.isHidden = true
                                self.lastKnownText = textView.text
                                self.pendingLocalSync = nil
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
                                self.pendingLocalSync = nil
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
                                self.pendingLocalSync = nil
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
                        EditorTextRange.contains($0.range, in: docLen) && $0.range.length > 0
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
                let safeEnd = max(safeLoc, EditorTextRange.offset(range.location, by: range.length, limit: ns.length))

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
                    let updatedText = textView.text
                    let updatedRange = textView.selectedRange
                    lastKnownText = updatedText
                    pendingLocalSync = nil
                    isInternalEdit = false
                    parent.onTextChange(updatedText, updatedRange)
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
                    let updatedText = textView.text
                    let updatedRange = textView.selectedRange
                    lastKnownText = updatedText
                    pendingLocalSync = nil
                    isInternalEdit = false
                    parent.onTextChange(updatedText, updatedRange)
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
                    let updatedText = textView.text
                    let updatedRange = textView.selectedRange
                    lastKnownText = updatedText
                    pendingLocalSync = nil
                    isInternalEdit = false
                    parent.onTextChange(updatedText, updatedRange)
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
            guard !isInternalEdit,
                  documentGate.acceptsEdits(for: parent.fileURL.standardizedFileURL.path) else { return }
            let previousText = lastKnownText
            let updatedText = textView.text
            guard updatedText != previousText else { return }
            let updatedRange = textView.selectedRange
            isInternalEdit = true
            lastKnownText = updatedText
            MainActor.assumeIsolated {
                if !self.isAcceptingGhostSuggestion {
                    self.dismissActiveInlineGhostSuggestion()
                }
            }
            if isUpdatingUIView {
                let expectedURL = parent.fileURL
                recordPendingLocalSync(
                    fileURL: expectedURL,
                    previousText: previousText,
                    updatedText: updatedText,
                    updatedRange: updatedRange
                )
                DispatchQueue.main.async { [weak self] in
                    guard let self,
                          self.loadedFileURL == expectedURL,
                          self.lastKnownText == updatedText else { return }
                    self.clearPendingLocalSyncIfMatching(fileURL: expectedURL, postEditText: updatedText)
                    self.parent.onTextChange(updatedText, updatedRange)
                }
            } else {
                pendingLocalSync = nil
                parent.onTextChange(updatedText, updatedRange)
            }
            MainActor.assumeIsolated {
                self.updateGhostOverlay(in: textView)
            }
            isInternalEdit = false
        }

        public func textViewDidChangeSelection(_ textView: TextView) {
            guard documentGate.acceptsEdits(for: parent.fileURL.standardizedFileURL.path) else { return }
            let selRange = textView.selectedRange
            guard selRange.location != NSNotFound, selRange.location >= 0,
                  selRange.length >= 0, selRange.length <= Int.max - selRange.location else { return }
            if isUpdatingUIView {
                let expectedURL = parent.fileURL
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.loadedFileURL == expectedURL else { return }
                    self.parent.onSelectionChange(selRange)
                }
            } else {
                parent.onSelectionChange(selRange)
            }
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
