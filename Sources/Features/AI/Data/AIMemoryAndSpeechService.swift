import AVFoundation
import Combine
import Darwin
import Foundation

// MARK: - 1. Persistent Global & Project AI Memory Service

@MainActor
public final class AIMemoryService: ObservableObject {
    public static let shared = AIMemoryService()

    @Published public private(set) var allItems: [AIMemoryItem] = []

    private let ioQueue = DispatchQueue(label: "com.dev.app3012.ai.memory.io", qos: .utility)
    private let storageURL: URL
    private var saveWorkItem: DispatchWorkItem?

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let directory = appSupport.appendingPathComponent("3012AIAgent", isDirectory: true)
        self.storageURL = directory.appendingPathComponent("ai_memories.json")
        loadFromDisk()
    }

    public func items(for workspaceRoot: URL?) -> [AIMemoryItem] {
        let normalizedRoot = Self.normalizedWorkspacePath(for: workspaceRoot)
        return allItems
            .filter { item in
                switch item.scope {
                case .global:
                    return true
                case .project:
                    guard let normalizedRoot,
                          let itemPath = AIMemoryCore.normalizeWorkspacePath(item.workspacePath) else {
                        return false
                    }
                    return itemPath == normalizedRoot
                }
            }
            .sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt {
                    return lhs.updatedAt > rhs.updatedAt
                }
                return lhs.createdAt > rhs.createdAt
            }
    }

    @discardableResult
    public func addMemory(content: String, scope: AIMemoryScope, workspaceRoot: URL?) -> String? {
        let validated: String
        switch AIMemoryCore.validateContent(content) {
        case .success(let clean):
            validated = clean
        case .failure(let error):
            return Self.errorDescription(for: error)
        }

        let resolvedWorkspacePath: String?
        switch scope {
        case .global:
            resolvedWorkspacePath = nil
        case .project:
            guard let normalized = Self.normalizedWorkspacePath(for: workspaceRoot) else {
                return "No active workspace folder available for project memory."
            }
            resolvedWorkspacePath = normalized
        }

        let normalizedKey = Self.dedupeKey(for: validated)
        if let existingIndex = allItems.firstIndex(where: { item in
            item.scope == scope
                && AIMemoryCore.normalizeWorkspacePath(item.workspacePath) == resolvedWorkspacePath
                && Self.dedupeKey(for: item.content) == normalizedKey
        }) {
            allItems[existingIndex].content = validated
            allItems[existingIndex].isEnabled = true
            allItems[existingIndex].updatedAt = Date()
            scheduleSave()
            return nil
        }

        let now = Date()
        let item = AIMemoryItem(
            content: validated,
            scope: scope,
            workspacePath: resolvedWorkspacePath,
            isEnabled: true,
            createdAt: now,
            updatedAt: now
        )
        allItems.insert(item, at: 0)
        scheduleSave()
        return nil
    }

    @discardableResult
    public func updateMemory(id: UUID, content: String, isEnabled: Bool) -> String? {
        guard let index = allItems.firstIndex(where: { $0.id == id }) else {
            return "Memory item not found."
        }
        let validated: String
        switch AIMemoryCore.validateContent(content) {
        case .success(let clean):
            validated = clean
        case .failure(let error):
            return Self.errorDescription(for: error)
        }

        allItems[index].content = validated
        allItems[index].isEnabled = isEnabled
        allItems[index].updatedAt = Date()
        scheduleSave()
        return nil
    }

    public func toggleMemory(id: UUID) {
        guard let index = allItems.firstIndex(where: { $0.id == id }) else { return }
        allItems[index].isEnabled.toggle()
        allItems[index].updatedAt = Date()
        scheduleSave()
    }

    public func deleteMemory(id: UUID) {
        let beforeCount = allItems.count
        allItems.removeAll { $0.id == id }
        if allItems.count != beforeCount {
            scheduleSave()
        }
    }

    public func syncProjectMemoriesWithRulesFile(workspaceRoot: URL) -> (imported: Int, exported: Int, error: String?) {
        guard let normalizedRoot = Self.normalizedWorkspacePath(for: workspaceRoot) else {
            return (0, 0, "Invalid workspace path.")
        }

        let rulesURL = workspaceRoot.appendingPathComponent(".3012rules")
        let rootCanon = WorkspaceManager.canonicalPath(workspaceRoot)
        let prefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let maxRulesBytes = 128 * 1024

        var st = Darwin.stat()
        let lstatRes = Darwin.lstat(rulesURL.path, &st)
        let lstatErrno = errno

        var fileExisted = false
        var existingMarkdown = ""
        if lstatRes == 0 {
            let modeType = UInt32(st.st_mode) & UInt32(S_IFMT)
            if modeType == UInt32(S_IFLNK) {
                return (0, 0, "Refused to sync symlinked .3012rules file.")
            }
            guard modeType == UInt32(S_IFREG) else {
                return (0, 0, "Refused to sync non-regular .3012rules path.")
            }
            guard let resolvedRulesCanon = Self.canonicalResolvedPath(for: rulesURL),
                  resolvedRulesCanon.hasPrefix(prefix) else {
                return (0, 0, "Refused to sync .3012rules outside workspace root.")
            }
            guard let snapshot = TextFileTransaction.readSnapshot(at: rulesURL, maxBytes: maxRulesBytes) else {
                return (0, 0, "Refused to sync .3012rules: file exceeds 128 KiB or is not valid UTF-8.")
            }
            fileExisted = true
            existingMarkdown = snapshot
        } else if lstatErrno != ENOENT {
            let reason = NSError(domain: NSPOSIXErrorDomain, code: Int(lstatErrno)).localizedDescription
            return (0, 0, "Failed to inspect .3012rules: \(reason)")
        } else {
            guard let resolvedRulesCanon = Self.canonicalResolvedPath(for: rulesURL),
                  resolvedRulesCanon.hasPrefix(prefix) else {
                return (0, 0, "Refused to sync .3012rules outside workspace root.")
            }
        }

        let parsedRules = AIMemoryCore.parseRulesMarkdown(AIMemoryCore.stripManagedRulesBlock(existingMarkdown))
        var existingKeys = Set(
            allItems
                .filter { $0.scope == .project && AIMemoryCore.normalizeWorkspacePath($0.workspacePath) == normalizedRoot }
                .map { Self.dedupeKey(for: $0.content) }
        )

        var importedCount = 0
        let now = Date()
        for rule in parsedRules {
            let key = Self.dedupeKey(for: rule)
            if existingKeys.insert(key).inserted {
                let newItem = AIMemoryItem(
                    content: rule,
                    scope: .project,
                    workspacePath: normalizedRoot,
                    isEnabled: true,
                    createdAt: now,
                    updatedAt: now
                )
                allItems.insert(newItem, at: 0)
                importedCount += 1
            }
        }

        if importedCount > 0 {
            scheduleSave()
        }

        let enabledProjectMemories = allItems.filter { item in
            item.scope == .project
                && item.isEnabled
                && AIMemoryCore.normalizeWorkspacePath(item.workspacePath) == normalizedRoot
        }

        let mergedMarkdown = AIMemoryCore.mergeIntoRulesMarkdown(
            existing: existingMarkdown,
            projectMemories: enabledProjectMemories
        )

        let shouldWriteFile = (mergedMarkdown != existingMarkdown)
            || (!fileExisted && !enabledProjectMemories.isEmpty)

        if shouldWriteFile {
            var writeStat = Darwin.stat()
            let writeLstatRes = Darwin.lstat(rulesURL.path, &writeStat)
            let writeLstatErrno = errno
            if writeLstatRes == 0 {
                let writeModeType = UInt32(writeStat.st_mode) & UInt32(S_IFMT)
                if writeModeType == UInt32(S_IFLNK) {
                    return (importedCount, 0, "Refused to sync symlinked .3012rules file.")
                }
                guard writeModeType == UInt32(S_IFREG) else {
                    return (importedCount, 0, "Refused to sync non-regular .3012rules path.")
                }
            } else if writeLstatErrno != ENOENT {
                let reason = NSError(domain: NSPOSIXErrorDomain, code: Int(writeLstatErrno)).localizedDescription
                return (importedCount, 0, "Failed to verify .3012rules before write: \(reason)")
            }
            guard let resolvedRulesCanon = Self.canonicalResolvedPath(for: rulesURL),
                  resolvedRulesCanon.hasPrefix(prefix) else {
                return (importedCount, 0, "Refused to sync .3012rules outside workspace root.")
            }

            do {
                try TextFileTransaction.write(mergedMarkdown, to: rulesURL)
            } catch {
                return (importedCount, 0, error.localizedDescription)
            }
        }

        var exportedKeys: Set<String> = []
        for item in enabledProjectMemories {
            if case .success(let valid) = AIMemoryCore.validateContent(item.content) {
                exportedKeys.insert(Self.dedupeKey(for: valid))
            }
        }

        return (importedCount, exportedKeys.count, nil)
    }

    public func memoryPromptContext(workspaceRoot: URL?) -> String {
        AIMemoryCore.renderPromptSection(
            items: allItems,
            workspacePath: Self.normalizedWorkspacePath(for: workspaceRoot)
        )
    }

    public func flushToDisk() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        persistSnapshot(allItems)
    }

    // MARK: Persistence & Normalization

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([AIMemoryItem].self, from: data) else {
            return
        }
        allItems = decoded.compactMap { item in
            guard case .success(let clean) = AIMemoryCore.validateContent(item.content) else {
                return nil
            }
            var sanitized = item
            sanitized.content = clean
            if sanitized.scope == .project {
                sanitized.workspacePath = AIMemoryCore.normalizeWorkspacePath(sanitized.workspacePath)
                guard sanitized.workspacePath != nil else { return nil }
            } else {
                sanitized.workspacePath = nil
            }
            return sanitized
        }
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let snapshot = allItems
        let url = storageURL
        let queue = ioQueue
        let work = DispatchWorkItem {
            Self.writeSnapshotToDisk(snapshot, to: url, on: queue)
        }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func persistSnapshot(_ snapshot: [AIMemoryItem]) {
        Self.writeSnapshotToDisk(snapshot, to: storageURL, on: ioQueue)
    }

    nonisolated private static func writeSnapshotToDisk(
        _ snapshot: [AIMemoryItem],
        to url: URL,
        on queue: DispatchQueue
    ) {
        queue.async {
            do {
                let dir = url.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                var dirValues = URLResourceValues()
                dirValues.isExcludedFromBackup = true
                var mutableDir = dir
                try? mutableDir.setResourceValues(dirValues)

                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                let data = try encoder.encode(snapshot)
                try data.write(to: url, options: .atomic)

                var fileValues = URLResourceValues()
                fileValues.isExcludedFromBackup = true
                var mutableURL = url
                try? mutableURL.setResourceValues(fileValues)
            } catch {
                // Best-effort local persistence
            }
        }
    }

    private static func canonicalResolvedPath(for url: URL) -> String? {
        let fm = FileManager.default
        var ancestor = url.standardizedFileURL
        var suffix: [String] = []
        while !fm.fileExists(atPath: ancestor.path) {
            var st = Darwin.stat()
            if Darwin.lstat(ancestor.path, &st) == 0,
               (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFLNK) {
                return nil
            }
            suffix.insert(ancestor.lastPathComponent, at: 0)
            let parent = ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else { return nil }
            ancestor = parent
        }
        var resolved = ancestor.resolvingSymlinksInPath().standardizedFileURL
        for component in suffix {
            resolved.appendPathComponent(component)
        }
        return WorkspaceManager.canonicalPath(resolved)
    }

    private static func normalizedWorkspacePath(for url: URL?) -> String? {
        guard let url else { return nil }
        return AIMemoryCore.normalizeWorkspacePath(WorkspaceManager.canonicalPath(url))
    }

    private static func dedupeKey(for text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .joined(separator: " ")
            .lowercased()
    }

    private static func errorDescription(for error: AIMemoryValidationError) -> String {
        switch error {
        case .empty:
            return "Memory content cannot be empty."
        case .tooLong(let max):
            return "Memory content exceeds \(max) characters."
        case .containsSecret:
            return "Memory rejected because it contains a secret token or credential."
        }
    }
}

// MARK: - 2. Text-to-Speech Service (AVSpeechSynthesizer)

private final class TrackedSpeechUtterance: AVSpeechUtterance {
    let trackingToken = UUID()
}

private final class SpeechObserverTokenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var token: NSObjectProtocol?

    func store(_ observer: NSObjectProtocol) {
        lock.lock()
        let previous = token
        token = observer
        lock.unlock()
        if let previous {
            NotificationCenter.default.removeObserver(previous)
        }
    }

    func remove() {
        lock.lock()
        let current = token
        token = nil
        lock.unlock()
        if let current {
            NotificationCenter.default.removeObserver(current)
        }
    }
}

@MainActor
public final class AISpeechService: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    public static let shared = AISpeechService()

    private static let handsFreeDefaultsKey = "ai.speech.handsFreeAutoSpeak"

    @Published public private(set) var speakingMessageID: UUID? = nil
    @Published public private(set) var isSpeaking: Bool = false
    @Published public var handsFreeAutoSpeak: Bool {
        didSet {
            UserDefaults.standard.set(handsFreeAutoSpeak, forKey: Self.handsFreeDefaultsKey)
        }
    }

    private let synthesizer = AVSpeechSynthesizer()
    private let interruptionObserverBox = SpeechObserverTokenBox()
    private var activeUtteranceToken: UUID? = nil
    private var ownsAudioSession: Bool = false

    private override init() {
        self.handsFreeAutoSpeak = UserDefaults.standard.bool(forKey: Self.handsFreeDefaultsKey)
        super.init()
        synthesizer.delegate = self
        let observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard let typeValue,
                  AVAudioSession.InterruptionType(rawValue: typeValue) == .began else {
                return
            }
            Task { @MainActor [weak self] in
                self?.stop(fromInterruption: true)
            }
        }
        interruptionObserverBox.store(observer)
    }

    deinit {
        interruptionObserverBox.remove()
    }

    public static func cleanTextForSpeech(_ markdown: String) -> String {
        guard !markdown.isEmpty else { return "" }
        var text = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // 1. Strip fenced code blocks (closed and unclosed) with a brief spoken pause separator.
        text = replacingRegex(#"```[\s\S]*?```"#, in: text, with: ". ")
        text = replacingRegex(#"~~~[\s\S]*?~~~"#, in: text, with: ". ")
        text = replacingRegex(#"```[\s\S]*$"#, in: text, with: ". ")
        text = replacingRegex(#"~~~[\s\S]*$"#, in: text, with: ". ")

        // 2. Strip markdown images and replace markdown links [label](url) -> label.
        text = replacingRegex(#"!\[([^\]]*)\]\([^)]+\)"#, in: text, with: "$1")
        text = replacingRegex(#"\[([^\]]+)\]\([^)]+\)"#, in: text, with: "$1")

        // 3. Strip raw URLs and inline HTML tags.
        text = replacingRegex(#"https?://\S+"#, in: text, with: "")
        text = replacingRegex(#"\bwww\.\S+"#, in: text, with: "")
        text = replacingRegex(#"<[^>]+>"#, in: text, with: " ")

        // 4. Strip inline backticks while preserving identifier text.
        text = text.replacingOccurrences(of: "`", with: "")

        // 5. Line-by-line cleanup of headings, blockquotes, bullets, rules, and table dividers.
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var cleanedLines: [String] = []
        cleanedLines.reserveCapacity(lines.count)

        for rawLine in lines {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            // Skip horizontal rules and markdown table divider rows.
            if matchesRegex(#"^[-*_]{3,}$"#, in: line) || matchesRegex(#"^\|?[\s:-]+\|[\s|:-]*$"#, in: line) {
                continue
            }

            // Strip ATX headings, blockquotes, task checkboxes, and bullet markers.
            line = replacingRegex(#"^#{1,6}\s+"#, in: line, with: "")
            line = replacingRegex(#"^(?:>\s*)+"#, in: line, with: "")
            line = replacingRegex(#"^[-*+•]\s+"#, in: line, with: "")
            line = replacingRegex(#"^\[[ xX]\]\s+"#, in: line, with: "")
            line = line.replacingOccurrences(of: "|", with: ", ")

            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            if !trimmedLine.isEmpty {
                cleanedLines.append(trimmedLine)
            }
        }

        var result = cleanedLines.joined(separator: " ")

        // 6. Strip bold, italic, and strikethrough markdown markers.
        result = result.replacingOccurrences(of: "~~", with: "")
        result = result.replacingOccurrences(of: "*", with: "")
        result = replacingRegex(#"(?<![A-Za-z0-9])_+([^_\n]+?)_+(?![A-Za-z0-9])"#, in: result, with: "$1")
        result = replacingRegex(#"(?:^|\s)_+(?:\s|$)"#, in: result, with: " ")

        // 7. Collapse whitespace and normalize repeated pause punctuation.
        result = result
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .joined(separator: " ")
        result = replacingRegex(#"(\.\s*){2,}"#, in: result, with: ". ")
        while result.hasPrefix(".") || result.hasPrefix(" ") {
            result.removeFirst()
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func speak(messageID: UUID, text: String, isVietnamese: Bool) {
        guard !AudioKeepAliveCoordinator.shared.isPausedForMicrophone else {
            return
        }
        let spokenText = Self.cleanTextForSpeech(text)
        guard !spokenText.isEmpty else {
            stop()
            return
        }

        if activeUtteranceToken != nil || synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }

        configureAudioSessionForSpeech()

        let useVietnamese = isVietnamese || Self.containsVietnameseDiacritics(spokenText)
        let preferredLanguage = useVietnamese ? "vi-VN" : "en-US"
        let voice = AVSpeechSynthesisVoice(language: preferredLanguage)
            ?? AVSpeechSynthesisVoice(language: "en-US")

        let utterance = TrackedSpeechUtterance(string: spokenText)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        utterance.pitchMultiplier = 1.0

        activeUtteranceToken = utterance.trackingToken

        speakingMessageID = messageID
        isSpeaking = true
        synthesizer.speak(utterance)
    }

    public func toggle(messageID: UUID, text: String, isVietnamese: Bool) {
        if isSpeaking && speakingMessageID == messageID {
            stop()
        } else {
            speak(messageID: messageID, text: text, isVietnamese: isVietnamese)
        }
    }

    public func stop() {
        stop(fromInterruption: false)
    }

    public func stop(fromInterruption: Bool) {
        activeUtteranceToken = nil
        synthesizer.stopSpeaking(at: .immediate)
        isSpeaking = false
        speakingMessageID = nil
        if fromInterruption {
            ownsAudioSession = false
            AudioKeepAliveCoordinator.shared.setSpeechPlaybackActive(false, deferSessionSync: true)
        } else {
            restoreAudioSessionAfterSpeech()
        }
    }

    // MARK: AVSpeechSynthesizerDelegate

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let finishedToken = (utterance as? TrackedSpeechUtterance)?.trackingToken
        Task { @MainActor [weak self] in
            self?.handleUtteranceCompleted(token: finishedToken)
        }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let cancelledToken = (utterance as? TrackedSpeechUtterance)?.trackingToken
        Task { @MainActor [weak self] in
            self?.handleUtteranceCompleted(token: cancelledToken)
        }
    }

    // MARK: Private Helpers

    private func handleUtteranceCompleted(token: UUID?) {
        guard let token, token == activeUtteranceToken else {
            return
        }
        activeUtteranceToken = nil
        isSpeaking = false
        speakingMessageID = nil
        restoreAudioSessionAfterSpeech()
    }

    private func configureAudioSessionForSpeech() {
        AudioKeepAliveCoordinator.shared.setSpeechPlaybackActive(true)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.mixWithOthers, .duckOthers])
        try? session.setActive(true)
        ownsAudioSession = true
    }

    private func restoreAudioSessionAfterSpeech() {
        guard ownsAudioSession else { return }
        ownsAudioSession = false
        AudioKeepAliveCoordinator.shared.setSpeechPlaybackActive(false)
        guard !AudioKeepAliveCoordinator.shared.isPausedForMicrophone else { return }
        let session = AVAudioSession.sharedInstance()
        if AudioKeepAliveCoordinator.shared.isActive {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try? session.setActive(true)
            AudioKeepAliveCoordinator.shared.ensurePlayingIfRequested()
        } else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private static func containsVietnameseDiacritics(_ text: String) -> Bool {
        let vietnameseChars = CharacterSet(
            charactersIn: "ăâđêôơưĂÂĐÊÔƠƯắằẳẵặấầẩẫậếềểễệốồổỗộớờởỡợứừửữựảãạẻẽẹỉĩịỏõọủũụỷỹỵẮẰẲẴẶẤẦẨẪẬẾỀỂỄỆỐỒỔỖỘỚỜỞỠỢỨỪỬỮỰẢÃẠẺẼẸỈĨỊỎÕỌỦŨỤỶỸỴ"
        )
        return text.unicodeScalars.contains { vietnameseChars.contains($0) }
    }

    private static func replacingRegex(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }

    private static func matchesRegex(_ pattern: String, in text: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return false
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }
}
