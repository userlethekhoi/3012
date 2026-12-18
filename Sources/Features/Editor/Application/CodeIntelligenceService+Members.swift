import Foundation
import Combine
import UIKit
import JavaScriptCore
import Runestone

extension CodeIntelligenceService {
    // MARK: - Member Access Context Extractor (`.` / `->` / `::`)
    static func extractMemberAccessContext(linePrefix: String, cursor: Int) -> (receiver: String, accessor: String, memberPrefix: String, replaceRange: NSRange)? {
        let pattern = #"([A-Za-z_][A-Za-z0-9_.]*)(\.|->|::)([A-Za-z0-9_]*)$"#
        guard let rx = try? NSRegularExpression(pattern: pattern),
              let m = rx.firstMatch(in: linePrefix, range: NSRange(location: 0, length: (linePrefix as NSString).length)) else {
            return nil
        }
        let ns = linePrefix as NSString
        let receiver = ns.substring(with: m.range(at: 1))
        let accessor = ns.substring(with: m.range(at: 2))
        let memberPrefix = ns.substring(with: m.range(at: 3))
        let memLen = (memberPrefix as NSString).length
        let repRange = NSRange(location: cursor - memLen, length: memLen)
        return (receiver, accessor, memberPrefix, repRange)
    }

    static func memberCatalog(receiver: String, accessor: String, language: CodeLanguage) -> [(label: String, template: String, detail: String, kind: CompletionKind)] {
        if accessor == "::" {
            if receiver == "std" {
                return [
                    ("cout", "cout << $0 << '\\n';", "std::ostream", .property),
                    ("cin", "cin >> $0;", "std::istream", .property),
                    ("vector", "vector<$0>", "Dynamic Array", .type),
                    ("string", "string", "UTF-8 String", .type),
                    ("unordered_map", "unordered_map<$0>", "Hash Table", .type),
                    ("map", "map<$0>", "Ordered Map", .type),
                    ("set", "set<$0>", "Ordered Set", .type),
                    ("priority_queue", "priority_queue<$0>", "Max/Min Heap", .type),
                    ("pair", "pair<$0>", "2-Tuple", .type),
                    ("sort", "sort($0.begin(), .end());", "<algorithm>", .function),
                    ("max", "max($0)", "<algorithm>", .function),
                    ("min", "min($0)", "<algorithm>", .function),
                    ("make_unique", "make_unique<$0>()", "<memory>", .function),
                    ("make_shared", "make_shared<$0>()", "<memory>", .function)
                ]
            }
            if language == .rust {
                return [
                    ("new", "new()", "Constructor", .function),
                    ("from", "from($0)", "From Trait", .function),
                    ("with_capacity", "with_capacity($0)", "Preallocate", .function),
                    ("default", "default()", "Default Trait", .function)
                ]
            }
        }

        // Specific Well-Known Receivers
        switch receiver {
        case "console":
            return [
                ("log", "log($0)", "Console Info", .method),
                ("error", "error($0)", "Console Error", .method),
                ("warn", "warn($0)", "Console Warning", .method),
                ("table", "table($0)", "Tabular View", .method),
                ("time", "time('$0')", "Start Timer", .method),
                ("timeEnd", "timeEnd('$0')", "End Timer", .method)
            ]
        case "document":
            return [
                ("querySelector", "querySelector('$0')", "Element | null", .method),
                ("querySelectorAll", "querySelectorAll('$0')", "NodeList", .method),
                ("getElementById", "getElementById('$0')", "HTMLElement | null", .method),
                ("createElement", "createElement('$0')", "HTMLElement", .method),
                ("addEventListener", "addEventListener('$0', (e) => {\n  \n})", "DOM Event", .method),
                ("body", "body", "HTMLBodyElement", .property)
            ]
        case "Math":
            return [
                ("max", "max($0)", "Number", .method),
                ("min", "min($0)", "Number", .method),
                ("floor", "floor($0)", "Integer Floor", .method),
                ("ceil", "ceil($0)", "Integer Ceil", .method),
                ("round", "round($0)", "Nearest Int", .method),
                ("random", "random()", "0.0 ..< 1.0", .method),
                ("sqrt", "sqrt($0)", "Square Root", .method)
            ]
        case "JSON":
            return [
                ("stringify", "stringify($0, null, 2)", "Serialize JSON", .method),
                ("parse", "parse($0)", "Parse JSON", .method)
            ]
        case "fmt":
            return [
                ("Println", "Println($0)", "fmt.Println", .function),
                ("Printf", "Printf(\"$0\\n\", )", "fmt.Printf", .function),
                ("Sprintf", "Sprintf(\"$0\", )", "Format String", .function),
                ("Errorf", "Errorf(\"$0\")", "Format Error", .function)
            ]
        case "System", "System.out":
            return receiver == "System"
                ? [("out.println", "out.println($0);", "Print Line", .method)]
                : [
                    ("println", "println($0);", "Print Line", .method),
                    ("printf", "printf(\"$0\\n\", );", "Formatted Print", .method),
                    ("print", "print($0);", "Print", .method)
                ]
        case "Console":
            return [
                ("WriteLine", "WriteLine($0);", "C# Stdout", .method),
                ("Write", "Write($0);", "C# Print", .method),
                ("ReadLine", "ReadLine()", "C# Stdin", .method)
            ]
        default:
            break
        }

        // Language-Specific Generic Member Suggestions
        switch language {
        case .cpp, .c:
            return [
                ("push_back", "push_back($0)", "Append Element", .method),
                ("emplace_back", "emplace_back($0)", "Construct In-Place", .method),
                ("pop_back", "pop_back()", "Remove Last", .method),
                ("begin", "begin()", "Iterator Start", .method),
                ("end", "end()", "Iterator End", .method),
                ("size", "size()", "Element Count", .method),
                ("empty", "empty()", "Bool", .method),
                ("clear", "clear()", "Remove All", .method),
                ("find", "find($0)", "Lookup Key", .method),
                ("insert", "insert($0)", "Insert Item", .method),
                ("erase", "erase($0)", "Remove Item", .method),
                ("substr", "substr($0)", "Substring", .method),
                ("first", "first", "Pair First", .property),
                ("second", "second", "Pair Second", .property)
            ]
        case .python:
            return [
                ("append", "append($0)", "list.append", .method),
                ("extend", "extend($0)", "list.extend", .method),
                ("pop", "pop()", "Remove & Return", .method),
                ("items", "items()", "dict (k, v)", .method),
                ("keys", "keys()", "dict keys", .method),
                ("values", "values()", "dict values", .method),
                ("get", "get($0)", "dict safe lookup", .method),
                ("split", "split($0)", "str.split", .method),
                ("join", "join($0)", "str.join", .method),
                ("strip", "strip()", "str.strip", .method),
                ("replace", "replace($0)", "str.replace", .method)
            ]
        case .javascript, .typescript, .tsx, .vue, .svelte, .astro:
            return [
                ("map", "map(($0) => )", "Array.map", .method),
                ("filter", "filter(($0) => )", "Array.filter", .method),
                ("reduce", "reduce((acc, $0) => acc, 0)", "Array.reduce", .method),
                ("forEach", "forEach(($0) => {\n  \n})", "Array.forEach", .method),
                ("find", "find(($0) => )", "Array.find", .method),
                ("includes", "includes($0)", "Contains", .method),
                ("push", "push($0)", "Array.push", .method),
                ("slice", "slice($0)", "Subarray/Str", .method),
                ("length", "length", "Count", .property),
                ("addEventListener", "addEventListener('$0', (e) => {})", "EventTarget", .method)
            ]
        case .rust:
            return [
                ("unwrap", "unwrap()", "Unwrap Option/Result", .method),
                ("expect", "expect(\"$0\")", "Unwrap with Message", .method),
                ("iter", "iter()", "Slice Iterator", .method),
                ("map", "map(|$0| )", "Iterator.map", .method),
                ("collect", "collect::<Vec<_>>()", "Collect Iterator", .method),
                ("clone", "clone()", "Clone Value", .method),
                ("len", "len()", "Length", .method),
                ("is_empty", "is_empty()", "Bool", .method),
                ("push", "push($0)", "Vec/String push", .method)
            ]
        case .swift:
            return [
                ("map", "map { $0 }", "Sequence.map", .method),
                ("filter", "filter { $0 }", "Sequence.filter", .method),
                ("compactMap", "compactMap { $0 }", "Non-nil map", .method),
                ("append", "append($0)", "Array.append", .method),
                ("count", "count", "Element Count", .property),
                ("isEmpty", "isEmpty", "Bool", .property),
                ("first", "first", "Optional First", .property)
            ]
        default:
            return []
        }
    }
}
