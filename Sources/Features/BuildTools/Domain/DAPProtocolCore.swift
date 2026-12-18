import Foundation

public struct DAPBreakpoint: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String { "\(relativePath):\(line)" }
    public let relativePath: String
    public let line: Int
    public let condition: String?
    public let enabled: Bool

    public init(
        relativePath: String,
        line: Int,
        condition: String? = nil,
        enabled: Bool = true
    ) {
        self.relativePath = relativePath
        self.line = line
        self.condition = condition
        self.enabled = enabled
    }
}

public struct DAPStackFrame: Identifiable, Codable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let sourcePath: String?
    public let line: Int
    public let column: Int

    public init(
        id: Int,
        name: String,
        sourcePath: String?,
        line: Int,
        column: Int = 1
    ) {
        self.id = id
        self.name = name
        self.sourcePath = sourcePath
        self.line = line
        self.column = column
    }
}

public struct DAPVariable: Identifiable, Codable, Equatable, Sendable {
    public var id: String { "\(name)#\(variablesReference)#\(typeName ?? "")" }
    public let name: String
    public let value: String
    public let typeName: String?
    public let variablesReference: Int

    public init(
        name: String,
        value: String,
        typeName: String? = nil,
        variablesReference: Int = 0
    ) {
        self.name = name
        self.value = value
        self.typeName = typeName
        self.variablesReference = variablesReference
    }
}

public enum DAPProtocolCore {
    public static let maxFrameBytes: Int = 2 * 1024 * 1024
    private static let maxHeaderBytes: Int = 16 * 1024

    public static func encodeFrame(payload: Data) -> Data {
        var result = Data("Content-Length: \(payload.count)\r\n\r\n".utf8)
        result.append(payload)
        return result
    }

    public static func encodeRequest(
        seq: Int,
        command: String,
        arguments: [String: Any]? = nil
    ) -> Data? {
        let trimmedCommand = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCommand.isEmpty, !debugCoreContainsControlOrNewline(trimmedCommand) else {
            return nil
        }
        var payloadDict: [String: Any] = [
            "seq": seq,
            "type": "request",
            "command": trimmedCommand
        ]
        if let arguments {
            payloadDict["arguments"] = arguments
        }
        guard JSONSerialization.isValidJSONObject(payloadDict),
              let jsonData = try? JSONSerialization.data(withJSONObject: payloadDict, options: [.sortedKeys]) else {
            return nil
        }
        return encodeFrame(payload: jsonData)
    }

    public static func extractFrames(from buffer: inout Data) -> [Data] {
        var frames: [Data] = []
        let crlfSeparator = Data("\r\n\r\n".utf8)
        let lfSeparator = Data("\n\n".utf8)

        while !buffer.isEmpty {
            let crlfRange = buffer.range(of: crlfSeparator)
            let lfRange = buffer.range(of: lfSeparator)

            let separatorRange: Range<Data.Index>?
            switch (crlfRange, lfRange) {
            case let (a?, b?):
                separatorRange = a.lowerBound <= b.lowerBound ? a : b
            case let (a?, nil):
                separatorRange = a
            case let (nil, b?):
                separatorRange = b
            case (nil, nil):
                separatorRange = nil
            }

            guard let headerEnd = separatorRange else {
                if buffer.count > maxHeaderBytes {
                    buffer.removeAll(keepingCapacity: false)
                }
                break
            }

            let headerData = buffer[buffer.startIndex..<headerEnd.lowerBound]
            let headerText = String(data: headerData, encoding: .utf8) ?? ""
            let bodyStart = headerEnd.upperBound

            guard let contentLength = parseContentLengthHeader(headerText),
                  contentLength >= 0,
                  contentLength <= maxFrameBytes else {
                // Always advance past invalid/oversized headers to prevent infinite loops.
                buffer = Data(buffer[bodyStart...])
                continue
            }

            let remainingBodyBytes = buffer.distance(from: bodyStart, to: buffer.endIndex)
            if remainingBodyBytes < contentLength {
                break
            }

            let bodyEnd = buffer.index(bodyStart, offsetBy: contentLength)
            let framePayload = Data(buffer[bodyStart..<bodyEnd])
            frames.append(framePayload)
            buffer = Data(buffer[bodyEnd...])
        }

        return frames
    }

    private static func parseContentLengthHeader(_ headerBlock: String) -> Int? {
        let lines = headerBlock.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for rawLine in lines {
            guard let colonIdx = rawLine.firstIndex(of: ":") else { continue }
            let key = rawLine[..<colonIdx].trimmingCharacters(in: .whitespaces).lowercased()
            guard key == "content-length" else { continue }
            let valueStr = rawLine[rawLine.index(after: colonIdx)...].trimmingCharacters(in: .whitespaces)
            guard !valueStr.isEmpty,
                  valueStr.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
                  let parsed = Int(valueStr) else {
                return nil
            }
            return parsed
        }
        return nil
    }

    public static func parseStackTraceResponse(_ data: Data) -> [DAPStackFrame] {
        guard let root = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            return []
        }
        let body = root["body"] as? [String: Any]
        let rawFrames = (body?["stackFrames"] as? [[String: Any]])
            ?? (root["stackFrames"] as? [[String: Any]])
            ?? []

        var result: [DAPStackFrame] = []
        result.reserveCapacity(rawFrames.count)
        for (idx, item) in rawFrames.enumerated() {
            let id = (item["id"] as? Int) ?? (idx + 1)
            let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let safeName = (name?.isEmpty == false) ? (name ?? "<frame>") : "<frame>"
            let sourceObj = item["source"] as? [String: Any]
            let sourcePath = (sourceObj?["path"] as? String)
                ?? (sourceObj?["name"] as? String)
                ?? (item["sourcePath"] as? String)
            let line = max(1, (item["line"] as? Int) ?? 1)
            let column = max(1, (item["column"] as? Int) ?? 1)
            result.append(DAPStackFrame(
                id: id,
                name: safeName,
                sourcePath: sourcePath,
                line: line,
                column: column
            ))
        }
        return result
    }

    public static func parseVariablesResponse(_ data: Data) -> [DAPVariable] {
        guard let root = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            return []
        }
        let body = root["body"] as? [String: Any]
        let rawVariables = (body?["variables"] as? [[String: Any]])
            ?? (root["variables"] as? [[String: Any]])
            ?? []

        var result: [DAPVariable] = []
        result.reserveCapacity(rawVariables.count)
        for item in rawVariables {
            guard let rawName = item["name"] as? String else { continue }
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let value: String
            if let str = item["value"] as? String {
                value = str
            } else if let anyVal = item["value"] {
                value = String(describing: anyVal)
            } else {
                value = ""
            }
            let typeName = item["type"] as? String
            let ref = (item["variablesReference"] as? Int) ?? 0
            result.append(DAPVariable(
                name: name,
                value: value,
                typeName: typeName,
                variablesReference: max(0, ref)
            ))
        }
        return result
    }

    public static func isSafeBreakpointCondition(_ rawCondition: String) -> Bool {
        debugCoreIsSafeBreakpointCondition(rawCondition)
    }

    public static func normalizeBreakpoints(_ breakpoints: [DAPBreakpoint]) -> [DAPBreakpoint] {
        var deduped: [String: DAPBreakpoint] = [:]
        for bp in breakpoints {
            guard let safePath = debugCoreValidatedRelativePath(bp.relativePath) else {
                continue
            }
            let clampedLine = max(1, bp.line)
            let cleanedCondition: String?
            if let rawCond = bp.condition {
                guard debugCoreIsSafeBreakpointCondition(rawCond) else {
                    continue
                }
                let trimmed = rawCond.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
                cleanedCondition = trimmed.isEmpty ? nil : trimmed
            } else {
                cleanedCondition = nil
            }
            let normalized = DAPBreakpoint(
                relativePath: safePath,
                line: clampedLine,
                condition: cleanedCondition,
                enabled: bp.enabled
            )
            deduped[normalized.id] = normalized
        }
        return deduped.values.sorted { lhs, rhs in
            if lhs.relativePath != rhs.relativePath {
                return lhs.relativePath < rhs.relativePath
            }
            return lhs.line < rhs.line
        }
    }

    public static func buildRemoteDebugInspectCommand(
        language: String,
        relativeFilePath: String,
        breakpoints: [DAPBreakpoint]
    ) -> String? {
        guard let safeTarget = debugCoreValidatedRelativePath(relativeFilePath) else {
            return nil
        }

        // Strict pre-validation: reject any breakpoint containing unsafe/sensitive paths
        // or unsafe/control/injection conditions.
        for bp in breakpoints {
            guard debugCoreValidatedRelativePath(bp.relativePath) != nil else {
                return nil
            }
            if let cond = bp.condition, !debugCoreIsSafeBreakpointCondition(cond) {
                return nil
            }
        }

        let activeBPs = normalizeBreakpoints(breakpoints).filter(\.enabled)
        let lang = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        switch lang {
        case "python", "py", "python3":
            let bpSpecs: [[String: Any]] = activeBPs.map { bp in
                var dict: [String: Any] = [
                    "path": bp.relativePath,
                    "line": bp.line
                ]
                if let cond = bp.condition {
                    dict["condition"] = cond
                }
                return dict
            }
            guard let jsonData = try? JSONSerialization.data(withJSONObject: bpSpecs, options: [.sortedKeys]),
                  let bpJSON = String(data: jsonData, encoding: .utf8) else {
                return nil
            }

            let pyScript = """
            import sys, os, json, bdb, ast
            target = os.path.abspath(sys.argv[1])
            bps = json.loads(sys.argv[2])
            _SAFE_BUILTINS = {'len': len, 'abs': abs, 'min': min, 'max': max, 'int': int, 'float': float, 'str': str, 'bool': bool}
            _SAFE_NODES = (
                ast.Expression, ast.Constant, ast.Name, ast.Load, ast.BoolOp, ast.And, ast.Or,
                ast.UnaryOp, ast.Not, ast.UAdd, ast.USub, ast.Invert, ast.BinOp, ast.Add, ast.Sub,
                ast.Mult, ast.Div, ast.FloorDiv, ast.Mod, ast.Pow, ast.BitAnd, ast.BitOr, ast.BitXor,
                ast.LShift, ast.RShift, ast.Compare, ast.Eq, ast.NotEq, ast.Lt, ast.LtE, ast.Gt, ast.GtE,
                ast.Is, ast.IsNot, ast.In, ast.NotIn, ast.Subscript, ast.Slice, ast.List, ast.Tuple,
                ast.Set, ast.Dict, ast.Attribute, ast.Call
            ) + ((ast.Index,) if hasattr(ast, 'Index') else ())
            def _safe_eval_cond(expr, f_globals, f_locals):
                tree = ast.parse(expr, mode='eval')
                for node in ast.walk(tree):
                    if not isinstance(node, _SAFE_NODES):
                        return False
                    if isinstance(node, ast.Name) and node.id.startswith('__'):
                        return False
                    if isinstance(node, ast.Attribute) and node.attr.startswith('_'):
                        return False
                    if isinstance(node, ast.Call):
                        if not isinstance(node.func, ast.Name) or node.func.id not in _SAFE_BUILTINS or node.keywords:
                            return False
                env = {k: v for k, v in f_globals.items() if k != '__builtins__'}
                env.update(f_locals)
                return bool(eval(compile(tree, '<bp>', 'eval'), {'__builtins__': _SAFE_BUILTINS}, env))
            class Snap(bdb.Bdb):
                def __init__(self):
                    super().__init__()
                    self.done = False
                def _matches(self, frame):
                    fn = os.path.abspath(frame.f_code.co_filename)
                    if not bps:
                        return fn == target
                    for bp in bps:
                        bp_abs = os.path.abspath(bp['path'])
                        if fn == bp_abs and frame.f_lineno == int(bp['line']):
                            cond = bp.get('condition')
                            if cond:
                                try:
                                    if not _safe_eval_cond(cond, frame.f_globals, frame.f_locals):
                                        continue
                                except Exception:
                                    continue
                            return True
                    return False
                def user_line(self, frame):
                    if self.done:
                        self.set_quit()
                        return
                    if self._matches(frame):
                        self.done = True
                        cur = frame
                        fid = 0
                        while cur is not None and fid < 32:
                            rel = os.path.relpath(cur.f_code.co_filename, os.getcwd())
                            print('===3012_DAP_FRAME==={}\\t{}\\t{}\\t{}\\t1'.format(fid, cur.f_code.co_name, rel, cur.f_lineno))
                            cur = cur.f_back
                            fid += 1
                        shown = 0
                        for k, v in sorted(frame.f_locals.items()):
                            if str(k).startswith('__') and str(k).endswith('__'):
                                continue
                            if shown >= 64:
                                break
                            r = repr(v).replace('\\r', ' ').replace('\\n', ' ')[:200]
                            print('===3012_DAP_VAR==={}\\t{}\\t{}'.format(k, type(v).__name__, r))
                            shown += 1
                        self.set_quit()
            with open(target, 'r', encoding='utf-8') as f:
                src = f.read()
            code = compile(src, target, 'exec')
            Snap().run(code, {'__name__': '__main__', '__file__': target})
            """
            let pyCmd = "python3 -c \(debugCoreShellSingleQuote(pyScript)) \(debugCoreShellSingleQuote("./" + safeTarget)) \(debugCoreShellSingleQuote(bpJSON)) < /dev/null"
            return debugCoreWrapWithTimeout(pyCmd, seconds: 30)

        case "cpp", "c++", "cc", "cxx", "c":
            guard debugCoreIsSafeGDBPath(safeTarget) else { return nil }
            for bp in breakpoints {
                guard debugCoreIsSafeGDBPath(bp.relativePath) else { return nil }
            }
            let compiler = (lang == "c") ? "gcc -std=c17 -g -O0" : "g++ -std=c++20 -g -O0"
            var gdbFlags: [String] = []
            if activeBPs.isEmpty {
                gdbFlags.append("-ex " + debugCoreShellSingleQuote("break main"))
            } else {
                for bp in activeBPs {
                    let breakCmd: String
                    if let cond = bp.condition, !cond.isEmpty {
                        breakCmd = "break \(bp.relativePath):\(bp.line) if \(cond)"
                    } else {
                        breakCmd = "break \(bp.relativePath):\(bp.line)"
                    }
                    gdbFlags.append("-ex " + debugCoreShellSingleQuote(breakCmd))
                }
            }
            gdbFlags.append("-ex " + debugCoreShellSingleQuote("run"))
            gdbFlags.append("-ex " + debugCoreShellSingleQuote("bt 32"))
            gdbFlags.append("-ex " + debugCoreShellSingleQuote("info locals"))
            gdbFlags.append("-ex " + debugCoreShellSingleQuote("quit"))
            let joinedFlags = gdbFlags.joined(separator: " ")
            let gdbCmd = "gdb -batch -nx \(joinedFlags) \"$T/prog\" < /dev/null"
            let timedGdb = debugCoreWrapWithTimeout(gdbCmd, seconds: 30)
            let linkFlag = (lang == "c") ? " -lm" : ""
            return "umask 077; T=$(mktemp -d /tmp/3012-dbg.XXXXXX) || exit 1; trap 'rm -rf \"$T\"' EXIT INT TERM; \(compiler) -o \"$T/prog\" \(debugCoreShellSingleQuote("./" + safeTarget))\(linkFlag) && \(timedGdb)"

        case "node", "js", "javascript", "ts", "typescript":
            let bpSpecs: [[String: Any]] = activeBPs.map { bp in
                var dict: [String: Any] = [
                    "path": bp.relativePath,
                    "line": bp.line
                ]
                if let cond = bp.condition {
                    dict["condition"] = cond
                }
                return dict
            }
            guard let jsonData = try? JSONSerialization.data(withJSONObject: bpSpecs, options: [.sortedKeys]),
                  let bpJSON = String(data: jsonData, encoding: .utf8) else {
                return nil
            }
            let nodeWrapper = """
            const inspector = require('inspector');
            const path = require('path');
            const url = require('url');
            const toFsPath = (u) => {
              if (!u) return '';
              if (u.startsWith('file://')) {
                try { return url.fileURLToPath(u); } catch (_) {
                  const stripped = u.replace(/^file:\\/\\//, '');
                  try { return decodeURIComponent(stripped); } catch (__) { return stripped; }
                }
              }
              return u;
            };
            const escapeRegex = (s) => s.replace(/[.*+?^${}()|[\\]\\\\]/g, '\\\\$&');
            const suffixRegex = (relPath) => {
              const raw = '/' + String(relPath).replace(/\\\\/g, '/').replace(/^\\/+/, '');
              const enc = encodeURI(raw);
              return enc === raw ? escapeRegex(raw) + '$' : '(?:' + escapeRegex(raw) + '|' + escapeRegex(enc) + ')$';
            };
            const target = path.resolve(process.argv[1]);
            const bps = JSON.parse(process.argv[2]);
            const session = new inspector.Session();
            session.connect();
            let done = false;
            const scripts = new Map();
            session.on('Debugger.scriptParsed', (m) => {
              scripts.set(m.params.scriptId, m.params.url || '');
            });
            const wantedPaths = bps.length > 0 ? bps.map((b) => path.resolve(b.path)) : [target];
            session.on('Debugger.paused', (m) => {
              if (done) { session.post('Debugger.resume'); return; }
              const frames = m.params.callFrames || [];
              const top = frames[0];
              if (!top) {
                session.post('Debugger.resume');
                return;
              }
              const topUrl = scripts.get(top.location.scriptId) || top.url || '';
              const normTop = toFsPath(topUrl);
              const resolvedTop = normTop ? path.resolve(normTop) : '';
              if (!wantedPaths.includes(resolvedTop)) {
                session.post('Debugger.resume');
                return;
              }
              done = true;
              frames.slice(0, 32).forEach((f, idx) => {
                const u = toFsPath(scripts.get(f.location.scriptId) || f.url || '');
                const rel = u ? path.relative(process.cwd(), u) : '<anonymous>';
                console.log('===3012_DAP_FRAME===' + idx + '\\t' + (f.functionName || '<anonymous>') + '\\t' + rel + '\\t' + (f.location.lineNumber + 1) + '\\t' + ((f.location.columnNumber || 0) + 1));
              });
              const localScope = (top.scopeChain || []).find((s) => s.type === 'local' || s.type === 'block');
              if (localScope && localScope.object && localScope.object.objectId) {
                session.post('Runtime.getProperties', { objectId: localScope.object.objectId, ownProperties: true }, (err, res) => {
                  if (!err && res && Array.isArray(res.result)) {
                    res.result.slice(0, 64).forEach((p) => {
                      if (!p.value) return;
                      const v = p.value.description !== undefined ? String(p.value.description) : String(p.value.value);
                      console.log('===3012_DAP_VAR===' + p.name + '\\t' + (p.value.type || 'any') + '\\t' + v.replace(/[\\r\\n]+/g, ' ').slice(0, 200));
                    });
                  }
                });
              }
              session.post('Debugger.disable');
              process.exit(0);
            });
            session.post('Debugger.enable');
            if (bps.length === 0) {
              const targetRel = path.relative(process.cwd(), target);
              session.post('Debugger.setBreakpointByUrl', { lineNumber: 0, urlRegex: suffixRegex(targetRel) });
            } else {
              bps.forEach((bp) => {
                const opts = { lineNumber: Math.max(0, Number(bp.line) - 1), urlRegex: suffixRegex(bp.path) };
                if (bp.condition) opts.condition = bp.condition;
                session.post('Debugger.setBreakpointByUrl', opts);
              });
            }
            require(target);
            """
            let nodeCmd = "node -e \(debugCoreShellSingleQuote(nodeWrapper)) -- \(debugCoreShellSingleQuote("./" + safeTarget)) \(debugCoreShellSingleQuote(bpJSON)) < /dev/null"
            return debugCoreWrapWithTimeout(nodeCmd, seconds: 30)

        default:
            return nil
        }
    }

    public static func parseDebugInspectOutput(_ output: String) -> (frames: [DAPStackFrame], variables: [DAPVariable]) {
        let cleaned = debugCoreStripANSI(output).replacingOccurrences(of: "\r\n", with: "\n")
        let lines = cleaned.components(separatedBy: "\n")

        var frames: [DAPStackFrame] = []
        var variables: [DAPVariable] = []
        var seenFrameKeys: Set<String> = []
        var seenVarNames: Set<String> = []

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            if line.hasPrefix("===3012_DAP_FRAME===") {
                let payload = String(line.dropFirst("===3012_DAP_FRAME===".count))
                let parts = payload.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                if parts.count >= 4 {
                    let fid = Int(parts[0]) ?? frames.count
                    let name = parts[1].isEmpty ? "<frame>" : parts[1]
                    let sourcePath = parts[2].isEmpty ? nil : parts[2]
                    let lineNum = max(1, Int(parts[3]) ?? 1)
                    let colNum = parts.count >= 5 ? max(1, Int(parts[4]) ?? 1) : 1
                    let key = "\(fid)|\(name)|\(sourcePath ?? "")|\(lineNum)"
                    if seenFrameKeys.insert(key).inserted {
                        frames.append(DAPStackFrame(
                            id: fid,
                            name: name,
                            sourcePath: sourcePath,
                            line: lineNum,
                            column: colNum
                        ))
                    }
                }
                continue
            }

            if line.hasPrefix("===3012_DAP_VAR===") {
                let payload = String(line.dropFirst("===3012_DAP_VAR===".count))
                let parts = payload.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                if parts.count >= 3, !parts[0].isEmpty {
                    let name = parts[0]
                    let typeName = parts[1].isEmpty ? nil : parts[1]
                    let val = parts[2...].joined(separator: "\t")
                    if seenVarNames.insert(name).inserted {
                        variables.append(DAPVariable(name: name, value: val, typeName: typeName, variablesReference: 0))
                    }
                } else if parts.count == 2, !parts[0].isEmpty {
                    let name = parts[0]
                    if seenVarNames.insert(name).inserted {
                        variables.append(DAPVariable(name: name, value: parts[1], typeName: nil, variablesReference: 0))
                    }
                }
                continue
            }

            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)

            if line.hasPrefix("#"), let regex = DebugCoreRegex.gdbFrame,
               let match = regex.firstMatch(in: line, options: [], range: fullRange) {
                let fidStr = nsLine.substring(with: match.range(at: 1))
                let fnName = nsLine.substring(with: match.range(at: 2))
                let srcPath: String? = match.range(at: 3).location != NSNotFound
                    ? nsLine.substring(with: match.range(at: 3)).trimmingCharacters(in: .whitespaces)
                    : nil
                let lineNum: Int = match.range(at: 4).location != NSNotFound
                    ? max(1, Int(nsLine.substring(with: match.range(at: 4))) ?? 1)
                    : 1
                let fid = Int(fidStr) ?? frames.count
                let key = "\(fid)|\(fnName)|\(srcPath ?? "")|\(lineNum)"
                if seenFrameKeys.insert(key).inserted {
                    frames.append(DAPStackFrame(
                        id: fid,
                        name: fnName,
                        sourcePath: srcPath,
                        line: lineNum,
                        column: 1
                    ))
                }
                continue
            }

            if !line.hasPrefix("Breakpoint ")
                && !line.hasPrefix("Temporary ")
                && !line.hasPrefix("Thread ")
                && !line.hasPrefix("Starting ")
                && !line.hasPrefix("[")
                && !line.hasPrefix("No locals"),
               let regex = DebugCoreRegex.gdbVar,
               let match = regex.firstMatch(in: line, options: [], range: fullRange) {
                let name = nsLine.substring(with: match.range(at: 1))
                let value = nsLine.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
                if seenVarNames.insert(name).inserted {
                    variables.append(DAPVariable(name: name, value: value, typeName: nil, variablesReference: 0))
                }
            }
        }

        return (frames, variables)
    }
}

// MARK: - #22 Test Explorer & LCOV Coverage
