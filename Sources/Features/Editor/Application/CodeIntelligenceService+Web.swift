import Foundation
import Combine
import UIKit
import JavaScriptCore
import Runestone

extension CodeIntelligenceService {
    // MARK: - Deep Step-by-Step HTML / XML / JSX Context Completions
    static func htmlContextCompletions(
        nsText: NSString,
        linePrefix: String,
        lineSuffix: String,
        cursor: Int
    ) -> [CompletionCandidate] {
        let voidTags: Set<String> = [
            "area", "base", "br", "col", "embed", "hr", "img", "input",
            "link", "meta", "param", "source", "track", "wbr"
        ]
        let blockTags: Set<String> = [
            "html", "head", "body", "div", "section", "main", "header", "footer",
            "nav", "article", "aside", "ul", "ol", "table", "thead", "tbody",
            "tr", "form", "select", "script", "style", "template"
        ]
        let nsPrefix = linePrefix as NSString

        // 1. Closing Tag Context: "</" or "</di"
        if let closeRx = try? NSRegularExpression(pattern: #"</([A-Za-z0-9-]*)$"#),
           let cm = closeRx.firstMatch(in: linePrefix, range: NSRange(location: 0, length: nsPrefix.length)) {
            let fullMatchRange = cm.range
            let query = nsPrefix.substring(with: cm.range(at: 1)).lowercased()
            let repRange = NSRange(location: cursor - fullMatchRange.length, length: fullMatchRange.length)

            let beforeLen = max(0, cursor - fullMatchRange.length)
            let scanLen = min(beforeLen, 20_000)
            let scanStart = beforeLen - scanLen
            let safeRange = nsText.rangeOfComposedCharacterSequences(for: NSRange(location: scanStart, length: scanLen))
            let scanSlice = nsText.substring(with: safeRange)

            var openStack: [String] = []
            if let tagRx = try? NSRegularExpression(pattern: #"<\s*(/?)\s*([a-zA-Z][a-zA-Z0-9-]*)([^>]*?)(/?)>"#) {
                let nsSlice = scanSlice as NSString
                for tm in tagRx.matches(in: scanSlice, range: NSRange(location: 0, length: nsSlice.length)) {
                    let isClose = nsSlice.substring(with: tm.range(at: 1)) == "/"
                    let tName = nsSlice.substring(with: tm.range(at: 2)).lowercased()
                    let isSelfClose = nsSlice.substring(with: tm.range(at: 4)) == "/"
                    if voidTags.contains(tName) || isSelfClose { continue }
                    if isClose {
                        if let idx = openStack.lastIndex(of: tName) {
                            openStack.removeSubrange(idx...)
                        }
                    } else {
                        openStack.append(tName)
                    }
                }
            }

            var orderedTags: [String] = []
            var seen = Set<String>()
            for t in openStack.reversed() {
                if seen.insert(t).inserted { orderedTags.append(t) }
            }
            for fallback in ["div", "span", "p", "section", "button", "a", "li", "ul", "body", "html", "head", "style", "script"] {
                if seen.insert(fallback).inserted { orderedTags.append(fallback) }
            }

            var results: [CompletionCandidate] = []
            for (idx, tag) in orderedTags.enumerated() {
                let score: Int
                if query.isEmpty {
                    score = 1600 - idx * 20
                } else {
                    let fs = fuzzyScore(query: query, candidate: tag)
                    guard fs > 0 else { continue }
                    score = fs + (openStack.last == tag ? 350 : (openStack.contains(tag) ? 200 : 0))
                }
                results.append(CompletionCandidate(
                    label: "</\(tag)>",
                    rawTemplate: "</\(tag)>$0",
                    detail: openStack.last == tag ? "Close <\(tag)>" : "Closing Tag",
                    kind: .emmet,
                    replaceRange: repRange,
                    score: score
                ))
            }
            results.sort { $0.score > $1.score }
            return Array(results.prefix(8))
        }

        // 2. Auto-Close Immediately After Opening Tag: "<div class=\"card\">"
        let trimmedPrefix = linePrefix.trimmingCharacters(in: .whitespaces)
        if !trimmedPrefix.hasSuffix("/>"),
           let justClosedRx = try? NSRegularExpression(pattern: #"<\s*([A-Za-z][A-Za-z0-9-]*)(?:\s+[^<>]*)?>$"#),
           let jm = justClosedRx.firstMatch(in: linePrefix, range: NSRange(location: 0, length: nsPrefix.length)) {
            let tag = nsPrefix.substring(with: jm.range(at: 1))
            let lowerTag = tag.lowercased()
            let trimmedSuffix = lineSuffix.trimmingCharacters(in: .whitespaces).lowercased()
            if !voidTags.contains(lowerTag) && !trimmedSuffix.hasPrefix("</\(lowerTag)") {
                let repRange = NSRange(location: cursor, length: 0)
                var items = [
                    CompletionCandidate(
                        label: "</\(tag)>",
                        rawTemplate: "$0</\(tag)>",
                        detail: "Auto-close <\(tag)>",
                        kind: .emmet,
                        replaceRange: repRange,
                        score: 1580
                    )
                ]
                if blockTags.contains(lowerTag) {
                    let indent = String(linePrefix.prefix { $0 == " " || $0 == "\t" })
                    items.append(CompletionCandidate(
                        label: "</\(tag)> (block)",
                        rawTemplate: "\n\(indent)  $0\n\(indent)</\(tag)>",
                        detail: "Multi-line <\(tag)>",
                        kind: .emmet,
                        replaceRange: repRange,
                        score: 1560
                    ))
                }
                return items
            }
        }

        // 3. Inside Unclosed Opening Tag: "<div " or "<input typ" or "<input type=\"b"
        if let openTagRx = try? NSRegularExpression(pattern: #"<\s*([A-Za-z][A-Za-z0-9-]*)(\s+[^<>]*)$"#),
           let om = openTagRx.firstMatch(in: linePrefix, range: NSRange(location: 0, length: nsPrefix.length)) {
            let tag = nsPrefix.substring(with: om.range(at: 1)).lowercased()
            let attrTail = nsPrefix.substring(with: om.range(at: 2))
            let nsTail = attrTail as NSString

            // 3a. Inside attribute value quotes: attr="valPrefix
            if let valRx = try? NSRegularExpression(pattern: #"\s([A-Za-z][A-Za-z0-9-:]*)=["']([^"'<>]*)$"#),
               let vm = valRx.firstMatch(in: attrTail, range: NSRange(location: 0, length: nsTail.length)) {
                let attrName = nsTail.substring(with: vm.range(at: 1)).lowercased()
                let valQuery = nsTail.substring(with: vm.range(at: 2))
                let repRange = NSRange(location: cursor - (valQuery as NSString).length, length: (valQuery as NSString).length)
                let suggestions = htmlAttributeValues(for: attrName, tag: tag)
                var out: [CompletionCandidate] = []
                for (idx, val) in suggestions.enumerated() {
                    let sc = valQuery.isEmpty ? (1300 - idx * 10) : fuzzyScore(query: valQuery, candidate: val)
                    guard sc > 0 else { continue }
                    out.append(CompletionCandidate(
                        label: val,
                        rawTemplate: val,
                        detail: "\(attrName) value",
                        kind: .property,
                        replaceRange: repRange,
                        score: sc
                    ))
                }
                out.sort { $0.score > $1.score }
                return Array(out.prefix(10))
            }

            // 3b. Attribute name completion (only when quotes are balanced)
            let doubleQuotes = attrTail.filter { $0 == "\"" }.count
            let singleQuotes = attrTail.filter { $0 == "'" }.count
            if doubleQuotes % 2 == 0 && singleQuotes % 2 == 0,
               let attrRx = try? NSRegularExpression(pattern: #"([A-Za-z-]*)$"#),
               let am = attrRx.firstMatch(in: attrTail, range: NSRange(location: 0, length: nsTail.length)) {
                let attrQuery = nsTail.substring(with: am.range(at: 1))
                let repRange = NSRange(location: cursor - (attrQuery as NSString).length, length: (attrQuery as NSString).length)
                let catalog = htmlAttributesCatalog(for: tag)
                var out: [CompletionCandidate] = []
                for (idx, item) in catalog.enumerated() {
                    let sc = attrQuery.isEmpty ? (1320 - idx * 10) : fuzzyScore(query: attrQuery, candidate: item.label)
                    guard sc > 0 else { continue }
                    out.append(CompletionCandidate(
                        label: item.label,
                        rawTemplate: item.template,
                        detail: item.detail,
                        kind: .property,
                        replaceRange: repRange,
                        score: sc
                    ))
                }
                out.sort { $0.score > $1.score }
                return Array(out.prefix(10))
            }
        }

        // 4. Opening Tag Trigger: "<" or "<di" or "<!"
        if let tagStartRx = try? NSRegularExpression(pattern: #"<([!A-Za-z0-9-]*)$"#),
           let tm = tagStartRx.firstMatch(in: linePrefix, range: NSRange(location: 0, length: nsPrefix.length)) {
            let fullMatch = tm.range
            let query = nsPrefix.substring(with: tm.range(at: 1))
            let repRange = NSRange(location: cursor - fullMatch.length, length: fullMatch.length)
            let tags = htmlTagCatalog()
            var out: [CompletionCandidate] = []
            for (idx, item) in tags.enumerated() {
                let sc: Int
                if query.isEmpty {
                    sc = 1480 - idx * 8
                } else {
                    let fs = fuzzyScore(query: query, candidate: item.tag)
                    guard fs > 0 else { continue }
                    sc = fs + 200
                }
                out.append(CompletionCandidate(
                    label: "<\(item.tag)>",
                    rawTemplate: item.template,
                    detail: item.detail,
                    kind: .emmet,
                    replaceRange: repRange,
                    score: sc
                ))
            }
            out.sort { $0.score > $1.score }
            return Array(out.prefix(12))
        }

        return []
    }

    private static func htmlTagCatalog() -> [(tag: String, template: String, detail: String)] {
        [
            ("div", "<div>$0</div>", "Container block"),
            ("div class", "<div class=\"$0\"></div>", "Div + class"),
            ("p", "<p>$0</p>", "Paragraph"),
            ("span", "<span>$0</span>", "Inline text"),
            ("h1", "<h1>$0</h1>", "Heading 1"),
            ("h2", "<h2>$0</h2>", "Heading 2"),
            ("h3", "<h3>$0</h3>", "Heading 3"),
            ("button", "<button type=\"button\">$0</button>", "Interactive button"),
            ("a", "<a href=\"$0\"></a>", "Hyperlink"),
            ("img", "<img src=\"$0\" alt=\"\" />", "Image element"),
            ("input", "<input type=\"text\" placeholder=\"$0\" />", "Form input"),
            ("form", "<form action=\"$0\" method=\"POST\">\n  \n</form>", "Form wrapper"),
            ("label", "<label for=\"$0\"></label>", "Input label"),
            ("textarea", "<textarea rows=\"4\" placeholder=\"$0\"></textarea>", "Multi-line text"),
            ("select", "<select name=\"$0\">\n  <option value=\"\"></option>\n</select>", "Dropdown select"),
            ("option", "<option value=\"$0\"></option>", "Select option"),
            ("ul", "<ul>\n  <li>$0</li>\n</ul>", "Unordered list"),
            ("ol", "<ol>\n  <li>$0</li>\n</ol>", "Ordered list"),
            ("li", "<li>$0</li>", "List item"),
            ("section", "<section>$0</section>", "Document section"),
            ("main", "<main>$0</main>", "Main content"),
            ("header", "<header>$0</header>", "Header section"),
            ("nav", "<nav>$0</nav>", "Navigation links"),
            ("article", "<article>$0</article>", "Article content"),
            ("aside", "<aside>$0</aside>", "Sidebar content"),
            ("footer", "<footer>$0</footer>", "Footer section"),
            ("table", "<table>\n  <thead>\n    <tr><th>$0</th></tr>\n  </thead>\n  <tbody>\n    <tr><td></td></tr>\n  </tbody>\n</table>", "HTML Table"),
            ("tr", "<tr>\n  <td>$0</td>\n</tr>", "Table row"),
            ("td", "<td>$0</td>", "Table cell"),
            ("th", "<th>$0</th>", "Table header cell"),
            ("script", "<script src=\"$0\"></script>", "External JS"),
            ("script inline", "<script>\n  $0\n</script>", "Inline JavaScript"),
            ("style", "<style>\n  $0\n</style>", "Inline CSS"),
            ("link", "<link rel=\"stylesheet\" href=\"$0style.css\" />", "Stylesheet link"),
            ("meta", "<meta name=\"$0\" content=\"\" />", "Metadata tag"),
            ("title", "<title>$0</title>", "Document title"),
            ("head", "<head>\n  <meta charset=\"UTF-8\" />\n  <title>$0</title>\n</head>", "Document head"),
            ("body", "<body>\n  $0\n</body>", "Document body"),
            ("!DOCTYPE html", "<!DOCTYPE html>\n<html lang=\"vi\">\n<head>\n  <meta charset=\"UTF-8\" />\n  <meta name=\"viewport\" content=\"width=device-width, initial-scale=1.0\" />\n  <title>$0</title>\n</head>\n<body>\n  \n</body>\n</html>", "HTML5 Skeleton"),
            ("br", "<br />", "Line break"),
            ("hr", "<hr />", "Horizontal rule"),
            ("iframe", "<iframe src=\"$0\" frameborder=\"0\"></iframe>", "Embedded frame"),
            ("canvas", "<canvas id=\"$0\" width=\"400\" height=\"300\"></canvas>", "2D/WebGL Canvas"),
            ("video", "<video src=\"$0\" controls></video>", "Video player"),
            ("audio", "<audio src=\"$0\" controls></audio>", "Audio player"),
            ("strong", "<strong>$0</strong>", "Bold importance"),
            ("code", "<code>$0</code>", "Inline code"),
            ("pre", "<pre><code>$0</code></pre>", "Code block")
        ]
    }

    private static func htmlAttributesCatalog(for tag: String) -> [(label: String, template: String, detail: String)] {
        var specific: [(String, String, String)] = []
        switch tag {
        case "a":
            specific = [
                ("href", "href=\"$0\"", "Link URL"),
                ("target", "target=\"_blank$0\"", "Open window/tab"),
                ("rel", "rel=\"noopener noreferrer$0\"", "Link relation"),
                ("download", "download=\"$0\"", "Download filename")
            ]
        case "img":
            specific = [
                ("src", "src=\"$0\"", "Image URL/path"),
                ("alt", "alt=\"$0\"", "Alternative text"),
                ("width", "width=\"$0\"", "Image width"),
                ("height", "height=\"$0\"", "Image height"),
                ("loading", "loading=\"lazy$0\"", "Lazy loading")
            ]
        case "link":
            specific = [
                ("rel", "rel=\"stylesheet$0\"", "Relation"),
                ("href", "href=\"$0\"", "Stylesheet URL"),
                ("type", "type=\"text/css$0\"", "MIME type")
            ]
        case "script":
            specific = [
                ("src", "src=\"$0\"", "Script file path"),
                ("type", "type=\"module$0\"", "ES Module / script type"),
                ("defer", "defer", "Defer execution"),
                ("async", "async", "Async download")
            ]
        case "input":
            specific = [
                ("type", "type=\"text$0\"", "Input type"),
                ("placeholder", "placeholder=\"$0\"", "Hint text"),
                ("name", "name=\"$0\"", "Field name"),
                ("value", "value=\"$0\"", "Initial value"),
                ("required", "required", "Required field"),
                ("disabled", "disabled", "Disable input"),
                ("autocomplete", "autocomplete=\"$0\"", "Browser autofill")
            ]
        case "button":
            specific = [
                ("type", "type=\"button$0\"", "button / submit / reset"),
                ("onclick", "onclick=\"$0\"", "Click handler"),
                ("disabled", "disabled", "Disable button")
            ]
        case "form":
            specific = [
                ("action", "action=\"$0\"", "Submit endpoint"),
                ("method", "method=\"POST$0\"", "HTTP method"),
                ("onsubmit", "onsubmit=\"$0\"", "Submit handler")
            ]
        case "meta":
            specific = [
                ("charset", "charset=\"UTF-8\"", "Document encoding"),
                ("name", "name=\"viewport$0\"", "Metadata key"),
                ("content", "content=\"$0\"", "Metadata content")
            ]
        case "label":
            specific = [("for", "for=\"$0\"", "Target input id")]
        case "video", "audio":
            specific = [
                ("src", "src=\"$0\"", "Media URL"),
                ("controls", "controls", "Show media controls"),
                ("autoplay", "autoplay", "Auto play"),
                ("loop", "loop", "Loop playback"),
                ("muted", "muted", "Mute audio")
            ]
        default:
            break
        }

        let globals: [(String, String, String)] = [
            ("class", "class=\"$0\"", "CSS classes"),
            ("id", "id=\"$0\"", "Unique element ID"),
            ("style", "style=\"$0\"", "Inline CSS style"),
            ("onclick", "onclick=\"$0\"", "Click JS handler"),
            ("oninput", "oninput=\"$0\"", "Input JS handler"),
            ("onchange", "onchange=\"$0\"", "Change JS handler"),
            ("title", "title=\"$0\"", "Hover tooltip"),
            ("data-", "data-$0=\"\"", "Custom data attribute"),
            ("aria-label", "aria-label=\"$0\"", "Accessibility label"),
            ("hidden", "hidden", "Hide element")
        ]
        var seen = Set<String>()
        return (specific + globals).filter { seen.insert($0.0).inserted }
    }

    private static func htmlAttributeValues(for attr: String, tag: String) -> [String] {
        switch attr {
        case "type":
            if tag == "button" { return ["button", "submit", "reset"] }
            if tag == "script" { return ["module", "text/javascript", "application/json"] }
            if tag == "link" { return ["text/css", "image/x-icon"] }
            return ["text", "button", "submit", "password", "email", "number", "checkbox", "radio", "file", "search", "date", "range", "hidden"]
        case "rel":
            return ["stylesheet", "icon", "noopener noreferrer", "preload", "preconnect", "canonical"]
        case "target":
            return ["_blank", "_self", "_parent", "_top"]
        case "method":
            return ["POST", "GET", "dialog"]
        case "loading":
            return ["lazy", "eager"]
        case "charset":
            return ["UTF-8"]
        case "lang":
            return ["vi", "en", "ja", "ko", "zh-CN"]
        case "name":
            return tag == "meta" ? ["viewport", "description", "keywords", "author", "theme-color"] : ["username", "email", "password", "search"]
        default:
            return []
        }
    }

    // MARK: - CSS Property Value Completion (`.css`, `.scss`, `<style>`)
    static func cssValueCompletions(linePrefix: String, cursor: Int) -> [CompletionCandidate]? {
        let nsPrefix = linePrefix as NSString
        guard let rx = try? NSRegularExpression(pattern: #"([a-zA-Z-]+)\s*:\s*([^;{}]*)$"#),
              let m = rx.firstMatch(in: linePrefix, range: NSRange(location: 0, length: nsPrefix.length)) else {
            return nil
        }
        let prop = nsPrefix.substring(with: m.range(at: 1)).lowercased()
        let valPrefix = nsPrefix.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
        let repLen = (nsPrefix.substring(with: m.range(at: 2)) as NSString).length
        let repRange = NSRange(location: cursor - repLen, length: repLen)

        let values: [String]
        switch prop {
        case "display":
            values = ["flex", "grid", "block", "inline-flex", "inline-block", "none"]
        case "position":
            values = ["relative", "absolute", "fixed", "sticky", "static"]
        case "justify-content":
            values = ["center", "space-between", "space-around", "flex-start", "flex-end", "space-evenly"]
        case "align-items":
            values = ["center", "flex-start", "flex-end", "stretch", "baseline"]
        case "flex-direction":
            values = ["row", "column", "row-reverse", "column-reverse"]
        case "text-align":
            values = ["center", "left", "right", "justify"]
        case "cursor":
            values = ["pointer", "default", "not-allowed", "grab", "text"]
        case "overflow", "overflow-x", "overflow-y":
            values = ["hidden", "auto", "scroll", "visible"]
        case "box-sizing":
            values = ["border-box", "content-box"]
        case "font-weight":
            values = ["600", "700", "500", "400", "bold", "normal"]
        default:
            return nil
        }

        var out: [CompletionCandidate] = []
        for (idx, val) in values.enumerated() {
            let sc = valPrefix.isEmpty ? (1250 - idx * 10) : fuzzyScore(query: valPrefix, candidate: val)
            guard sc > 0 else { continue }
            out.append(CompletionCandidate(
                label: val,
                rawTemplate: "\(val);$0",
                detail: "\(prop) value",
                kind: .property,
                replaceRange: repRange,
                score: sc
            ))
        }
        out.sort { $0.score > $1.score }
        return out.isEmpty ? nil : out
    }

    // MARK: - Emmet HTML / JSX Abbreviation Expander
    static func tryExpandEmmet(linePrefix: String, cursor: Int) -> CompletionCandidate? {
        guard let last = linePrefix.last, !last.isWhitespace else { return nil }
        let trimmedLeft = linePrefix.trimmingCharacters(in: .whitespaces)
        guard !trimmedLeft.isEmpty, !trimmedLeft.contains(" "), !trimmedLeft.hasPrefix("<") else { return nil }

        let repLen = (trimmedLeft as NSString).length
        guard cursor >= repLen else { return nil }
        let repRange = NSRange(location: cursor - repLen, length: repLen)

        if trimmedLeft == "!" {
            let html5 = """
            <!DOCTYPE html>
            <html lang="en">
            <head>
              <meta charset="UTF-8" />
              <meta name="viewport" content="width=device-width, initial-scale=1.0" />
              <title>$0Document</title>
            </head>
            <body>
            \u{20}\u{20}
            </body>
            </html>
            """
            return CompletionCandidate(label: "! (HTML5 Boilerplate)", rawTemplate: html5, detail: "Emmet Abbreviation", kind: .emmet, replaceRange: repRange, score: 1400)
        }

        // ul>li*N pattern
        if let multRx = try? NSRegularExpression(pattern: #"^([a-zA-Z][a-zA-Z0-9]*)>([a-zA-Z][a-zA-Z0-9]*)\*(\d{1,2})$"#),
           let m = multRx.firstMatch(in: trimmedLeft, range: NSRange(location: 0, length: repLen)) {
            let ns = trimmedLeft as NSString
            let parent = ns.substring(with: m.range(at: 1))
            let child = ns.substring(with: m.range(at: 2))
            let count = min(max(Int(ns.substring(with: m.range(at: 3))) ?? 3, 1), 12)
            let children = (0..<count).map { idx in
                idx == 0 ? "  <\(child)>$0</\(child)>" : "  <\(child)></\(child)>"
            }.joined(separator: "\n")
            let expanded = "<\(parent)>\n\(children)\n</\(parent)>"
            return CompletionCandidate(label: trimmedLeft, rawTemplate: expanded, detail: "Emmet Repeat", kind: .emmet, replaceRange: repRange, score: 1380)
        }

        // tag.class1.class2 or tag#id.class or .class
        if let tagClassRx = try? NSRegularExpression(pattern: #"^([a-zA-Z][a-zA-Z0-9]*)?(#[a-zA-Z0-9_-]+)?((\.[a-zA-Z0-9_-]+)+)$"#),
           let m = tagClassRx.firstMatch(in: trimmedLeft, range: NSRange(location: 0, length: repLen)) {
            let ns = trimmedLeft as NSString
            let tag = m.range(at: 1).location != NSNotFound ? ns.substring(with: m.range(at: 1)) : "div"
            let idPart = m.range(at: 2).location != NSNotFound ? String(ns.substring(with: m.range(at: 2)).dropFirst()) : nil
            let classesPart = ns.substring(with: m.range(at: 3)).split(separator: ".").joined(separator: " ")
            var attrs = ""
            if let idPart { attrs += " id=\"\(idPart)\"" }
            if !classesPart.isEmpty { attrs += " class=\"\(classesPart)\"" }
            let expanded = "<\(tag)\(attrs)>$0</\(tag)>"
            return CompletionCandidate(label: trimmedLeft, rawTemplate: expanded, detail: "Emmet → <\(tag)\(attrs)>", kind: .emmet, replaceRange: repRange, score: 1360)
        }

        return nil
    }
}
