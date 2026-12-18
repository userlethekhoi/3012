import Foundation

public enum NotebookCellKind: String, Codable, Equatable, CaseIterable, Sendable {
    case markdown
    case code
    case raw
}

public struct NotebookCell: Identifiable, Equatable, Sendable {
    public let id: String
    public var kind: NotebookCellKind
    public var source: String
    public var outputs: [String]
    public var executionCount: Int?

    public init(
        id: String = UUID().uuidString,
        kind: NotebookCellKind,
        source: String,
        outputs: [String] = [],
        executionCount: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.source = source
        self.outputs = outputs
        self.executionCount = executionCount
    }
}

public struct JupyterNotebookDocument: Equatable, Sendable {
    public var languageName: String
    public var cells: [NotebookCell]

    public init(languageName: String = "python", cells: [NotebookCell] = []) {
        self.languageName = languageName
        self.cells = cells
    }
}

public enum JupyterNotebookError: Error, LocalizedError, Equatable, Sendable {
    case invalidJSON
    case invalidStructure(String)

    public var errorDescription: String? {
        switch self {
        case .invalidJSON:
            return "Invalid Jupyter Notebook JSON."
        case .invalidStructure(let detail):
            return "Invalid Jupyter Notebook structure: \(detail)"
        }
    }
}

public enum JupyterNotebookCore {
    public static func parse(data: Data) throws -> JupyterNotebookDocument {
        let rawObj: Any
        do {
            rawObj = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw JupyterNotebookError.invalidJSON
        }
        guard let root = rawObj as? [String: Any] else {
            throw JupyterNotebookError.invalidStructure("Root JSON must be an object.")
        }
        guard let rawCells = root["cells"] as? [[String: Any]] else {
            throw JupyterNotebookError.invalidStructure("Missing 'cells' array.")
        }

        let metadata = root["metadata"] as? [String: Any]
        let kernelspec = metadata?["kernelspec"] as? [String: Any]
        let langInfo = metadata?["language_info"] as? [String: Any]
        let languageName = (kernelspec?["language"] as? String)
            ?? (langInfo?["name"] as? String)
            ?? "python"

        var parsedCells: [NotebookCell] = []
        parsedCells.reserveCapacity(rawCells.count)

        for (idx, cellDict) in rawCells.enumerated() {
            let rawType = (cellDict["cell_type"] as? String)?.lowercased() ?? "raw"
            let kind = NotebookCellKind(rawValue: rawType) ?? .raw
            let cellID = (cellDict["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? "cell-\(idx + 1)"
            let source = flattenTextField(cellDict["source"])

            let execCount: Int?
            if let rawExec = cellDict["execution_count"], !Self.isJSONBool(rawExec), let intVal = rawExec as? Int {
                execCount = intVal
            } else {
                execCount = nil
            }

            var outputs: [String] = []
            if let rawOutputs = cellDict["outputs"] as? [[String: Any]] {
                for outObj in rawOutputs {
                    let outType = (outObj["output_type"] as? String)?.lowercased() ?? ""
                    if outType == "stream" {
                        let txt = flattenTextField(outObj["text"])
                        if !txt.isEmpty {
                            outputs.append(txt)
                        }
                    } else if outType == "execute_result" || outType == "display_data" {
                        if let dataDict = outObj["data"] as? [String: Any] {
                            let plain = flattenTextField(dataDict["text/plain"])
                            if !plain.isEmpty {
                                outputs.append(plain)
                            }
                        }
                    } else if outType == "error" {
                        let ename = (outObj["ename"] as? String) ?? "Error"
                        let evalue = (outObj["evalue"] as? String) ?? ""
                        let summary = evalue.isEmpty ? ename : "\(ename): \(evalue)"
                        outputs.append(summary)
                    }
                }
            }

            parsedCells.append(NotebookCell(
                id: cellID,
                kind: kind,
                source: source,
                outputs: outputs,
                executionCount: execCount
            ))
        }

        return JupyterNotebookDocument(
            languageName: languageName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "python" : languageName,
            cells: parsedCells
        )
    }

    public static func serialize(_ doc: JupyterNotebookDocument) throws -> Data {
        let lang = doc.languageName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "python"
            : doc.languageName
        let displayName = lang.lowercased() == "python" ? "Python 3" : lang.capitalized
        let kernelName = lang.lowercased() == "python" ? "python3" : lang.lowercased()

        let cellsJSON: [[String: Any]] = doc.cells.map { cell in
            var dict: [String: Any] = [
                "id": cell.id,
                "cell_type": cell.kind.rawValue,
                "metadata": [String: Any](),
                "source": splitNotebookLines(cell.source)
            ]
            if cell.kind == .code {
                if let execCount = cell.executionCount {
                    dict["execution_count"] = execCount
                } else {
                    dict["execution_count"] = NSNull()
                }
                let serializedOutputs: [[String: Any]] = cell.outputs.map { text in
                    [
                        "output_type": "stream",
                        "name": "stdout",
                        "text": splitNotebookLines(text)
                    ]
                }
                dict["outputs"] = serializedOutputs
            }
            return dict
        }

        let payload: [String: Any] = [
            "cells": cellsJSON,
            "metadata": [
                "kernelspec": [
                    "display_name": displayName,
                    "language": lang,
                    "name": kernelName
                ],
                "language_info": [
                    "name": lang
                ]
            ],
            "nbformat": 4,
            "nbformat_minor": 5
        ]

        return try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
    }

    private static func isJSONBool(_ value: Any) -> Bool {
        #if os(Linux)
        return value is Bool
        #else
        if let num = value as? NSNumber, type(of: num) == type(of: NSNumber(value: true)) {
            return true
        }
        return false
        #endif
    }

    private static func flattenTextField(_ raw: Any?) -> String {
        if let str = raw as? String {
            return str
        }
        if let lines = raw as? [String] {
            return lines.joined()
        }
        return ""
    }

    private static func splitNotebookLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var result: [String] = []
        var lineStart = normalized.startIndex
        var idx = normalized.startIndex
        while idx < normalized.endIndex {
            if normalized[idx] == "\n" {
                let nextIdx = normalized.index(after: idx)
                result.append(String(normalized[lineStart..<nextIdx]))
                lineStart = nextIdx
            }
            idx = normalized.index(after: idx)
        }
        if lineStart < normalized.endIndex {
            result.append(String(normalized[lineStart..<normalized.endIndex]))
        }
        return result
    }
}

// MARK: - #14 Hex Dump Binary Formatter
