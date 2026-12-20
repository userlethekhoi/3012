import Darwin
import SwiftUI
import UIKit
import SwiftTerm
import ZIPFoundation

extension SwiftTermTerminalContainer.Coordinator {
    // MARK: - TerminalViewDelegate
    public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        Task { @MainActor in
            if parent.sshService.isConnected {
                parent.sshService.resizePTY(cols: newCols, rows: newRows)
            } else {
                unixEngine.updateWindowSize(cols: newCols, rows: newRows)
            }
        }
    }

    public func setTerminalTitle(source: TerminalView, title: String) {}
    public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    public func send(source: TerminalView, data: ArraySlice<UInt8>) {
        let bytes = Array(data)
        Task { @MainActor in
            if parent.sshService.isConnected {
                parent.sshService.sendPTYInput(bytes)
            } else {
                handleLocalShellBytes(bytes, in: source)
            }
        }
    }

    public func scrolled(source: TerminalView, position: Double) {}

    public func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AgentToolkitV3Core.isAllowedAgentHTTPURL(trimmed, allowedLiveServerPort: 5500),
              let url = URL(string: trimmed) else {
            return
        }
        Task { @MainActor in
            guard !self.parent.appInteractions.isLocked() else { return }
            UIApplication.shared.open(url)
        }
    }

    public func bell(source: TerminalView) {}

    public func clipboardCopy(source: TerminalView, content: Data) {
        if let str = String(data: content, encoding: .utf8) {
            UIPasteboard.general.string = str
        }
    }

    public func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    public func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
