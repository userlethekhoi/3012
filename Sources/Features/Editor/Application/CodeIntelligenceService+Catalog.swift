import Foundation
import Combine
import UIKit
import JavaScriptCore
import Runestone

extension CodeIntelligenceService {
    static func smartLanguageCatalog(for language: CodeLanguage) -> [(label: String, template: String, detail: String, kind: CompletionKind)] {
        switch language {
        case .cpp, .c, .objectiveC:
            return [
                ("for (int i...)", "for (int i = 0; i < $0; ++i) {\n    \n}", "Indexed Loop", .snippet),
                ("for (auto&...)", "for (const auto& item : $0) {\n    \n}", "Range-Based Loop", .snippet),
                ("if (...)", "if ($0) {\n    \n}", "Conditional Block", .snippet),
                ("while (...)", "while ($0) {\n    \n}", "While Loop", .snippet),
                ("main", "int main() {\n    $0\n    return 0;\n}", "Entry Point", .snippet),
                ("#include <>", "#include <$0>", "System Header", .module),
                ("std::cout", "std::cout << $0 << '\\n';", "Standard Output", .function),
                ("std::cin", "std::cin >> $0;", "Standard Input", .function),
                ("std::vector", "std::vector<$0>", "Dynamic Array", .type),
                ("std::string", "std::string", "String Type", .type),
                ("std::unordered_map", "std::unordered_map<$0>", "Hash Map", .type),
                ("std::sort", "std::sort($0.begin(), .end());", "Sort Container", .function),
                ("std::pair", "std::pair<$0>", "Tuple Pair", .type),
                ("push_back", "push_back($0)", "Append Item", .method),
                ("printf", "printf(\"$0\\n\");", "C Printf", .function),
                ("scanf", "scanf(\"$0\", );", "C Scanf", .function),
                ("constexpr", "constexpr ", "Compile-Time", .keyword),
                ("nullptr", "nullptr", "Null Pointer", .keyword),
                ("struct", "struct $0 {\n    \n};", "Struct Definition", .keyword),
                ("class", "class $0 {\npublic:\n    \n};", "Class Definition", .keyword),
                ("return", "return $0;", "Return Statement", .keyword),
                ("%hook", "%hook $0\n\n%end", "Logos Hook Class", .snippet),
                ("%orig", "%orig($0);", "Call Original IMP", .function),
                ("%ctor", "%ctor {\n    $0\n}", "Tweak Constructor", .snippet),
                ("%dtor", "%dtor {\n    $0\n}", "Tweak Destructor", .snippet),
                ("%group", "%group $0\n\n%end", "Logos Hook Group", .snippet),
                ("%init", "%init($0);", "Initialize Group", .function),
                ("%property", "%property (nonatomic, strong) $0;", "Logos Dynamic Property", .keyword),
                ("%new", "%new\n- (void)$0 {\n    \n}", "Add Method to Class", .snippet),
                ("%c()", "%c($0)", "Runtime Class Lookup", .function),
                ("MSHookFunction", "MSHookFunction((void *)$0, (void *)new_fn, (void **)&orig_fn);", "CydiaSubstrate Hook C", .function),
                ("MSHookMessageEx", "MSHookMessageEx(objc_getClass(\"$0\"), @selector(), (IMP)new_imp, (IMP *)&orig_imp);", "Substrate Hook ObjC", .function)
            ]

        case .python:
            return [
                ("def", "def $0():\n    pass", "Function Definition", .snippet),
                ("class", "class $0:\n    def __init__(self):\n        pass", "Class Definition", .snippet),
                ("for in range", "for i in range($0):\n    ", "Range Loop", .snippet),
                ("ifmain", "if __name__ == \"__main__\":\n    $0", "Main Guard", .snippet),
                ("try/except", "try:\n    $0\nexcept Exception as err:\n    print(err)", "Error Handler", .snippet),
                ("with open", "with open(\"$0\", \"r\", encoding=\"utf-8\") as f:\n    data = f.read()", "Read File", .snippet),
                ("print", "print($0)", "Built-in Output", .function),
                ("input", "input($0)", "Built-in Input", .function),
                ("enumerate", "enumerate($0)", "Indexed Iterable", .function),
                ("isinstance", "isinstance($0, )", "Type Check", .function),
                ("sorted", "sorted($0)", "Sorted List", .function),
                ("len", "len($0)", "Length", .function),
                ("async def", "async def $0():\n    ", "Async Coroutine", .keyword),
                ("import", "import $0", "Import Module", .keyword),
                ("from import", "from $0 import ", "Named Import", .keyword),
                ("return", "return $0", "Return Value", .keyword)
            ]

        case .javascript, .typescript, .tsx:
            return [
                ("const", "const $0 = ", "Constant Binding", .keyword),
                ("let", "let $0 = ", "Mutable Binding", .keyword),
                ("return", "return $0;", "Return Value", .keyword),
                ("if (...)", "if ($0) {\n  \n}", "Conditional Block", .snippet),
                ("for (...)", "for (let i = 0; i < $0; i++) {\n  \n}", "For Loop", .snippet),
                ("console.log", "console.log($0);", "Log Output", .method),
                ("console.error", "console.error($0);", "Log Error", .method),
                ("function", "function $0() {\n  \n}", "Function Declaration", .snippet),
                ("async function", "async function $0() {\n  \n}", "Async Function", .snippet),
                ("arrow fn", "const $0 = () => {\n  \n};", "Arrow Function", .snippet),
                ("fetch", "const res = await fetch('$0');\nconst data = await res.json();", "Fetch JSON", .snippet),
                ("try/catch", "try {\n  $0\n} catch (err) {\n  console.error(err);\n}", "Try/Catch Block", .snippet),
                ("interface", "interface $0 {\n  \n}", "TS Interface", .type),
                ("type", "type $0 = ", "TS Type Alias", .type),
                ("document.querySelector", "document.querySelector('$0')", "DOM Query", .method),
                ("document.getElementById", "document.getElementById('$0')", "DOM by ID", .method),
                ("addEventListener", "addEventListener('$0', (e) => {\n  \n});", "Event Listener", .method),
                ("Promise.all", "await Promise.all([$0])", "Concurrent Promises", .method),
                ("setTimeout", "setTimeout(() => {\n  $0\n}, 300);", "Timer", .function),
                ("export default", "export default $0", "ES Module Export", .keyword),
                ("import from", "import { $0 } from '';", "ES Module Import", .keyword)
            ]

        case .rust:
            return [
                ("fn main", "fn main() {\n    $0\n}", "Entry Point", .snippet),
                ("println!", "println!(\"$0\");", "Stdout Macro", .function),
                ("eprintln!", "eprintln!(\"$0\");", "Stderr Macro", .function),
                ("format!", "format!(\"$0\")", "String Macro", .function),
                ("vec!", "vec![$0]", "Vec Macro", .function),
                ("struct", "#[derive(Debug, Clone)]\nstruct $0 {\n    \n}", "Struct + Derive", .snippet),
                ("enum", "#[derive(Debug, Clone)]\nenum $0 {\n    \n}", "Enum + Derive", .snippet),
                ("impl", "impl $0 {\n    \n}", "Implementation", .snippet),
                ("match", "match $0 {\n    _ => {}\n}", "Pattern Match", .snippet),
                ("let mut", "let mut $0 = ", "Mutable Binding", .keyword),
                ("Result", "Result<$0, Box<dyn std::error::Error>>", "Result Type", .type),
                ("Option", "Option<$0>", "Option Type", .type),
                ("HashMap", "std::collections::HashMap<$0>", "HashMap", .type)
            ]

        case .go:
            return [
                ("func main", "func main() {\n\t$0\n}", "Entry Point", .snippet),
                ("fmt.Println", "fmt.Println($0)", "Print Line", .function),
                ("fmt.Printf", "fmt.Printf(\"$0\\n\", )", "Formatted Print", .function),
                ("iferr", "if err != nil {\n\treturn $0err\n}", "Go Error Guard", .snippet),
                ("for range", "for i, v := range $0 {\n\t\n}", "Range Loop", .snippet),
                ("struct", "type $0 struct {\n\t\n}", "Struct Type", .snippet),
                ("interface", "type $0 interface {\n\t\n}", "Interface Type", .snippet),
                ("make slice", "make([]$0, 0)", "Allocate Slice", .function),
                ("make map", "make(map[string]$0)", "Allocate Map", .function),
                ("go func", "go func() {\n\t$0\n}()", "Goroutine", .snippet)
            ]

        case .java, .kotlin, .csharp, .dart:
            return [
                ("main", language == .kotlin ? "fun main() {\n    $0\n}" : (language == .csharp ? "static void Main(string[] args) {\n    $0\n}" : "public static void main(String[] args) {\n    $0\n}"), "Entry Point", .snippet),
                ("println", language == .csharp ? "Console.WriteLine($0);" : (language == .java ? "System.out.println($0);" : "println($0)"), "Print Output", .function),
                ("for", "for (int i = 0; i < $0; i++) {\n    \n}", "For Loop", .snippet),
                ("class", "public class $0 {\n    \n}", "Class Declaration", .type),
                ("interface", "public interface $0 {\n    \n}", "Interface", .type),
                ("try/catch", "try {\n    $0\n} catch (Exception e) {\n    \n}", "Exception Handler", .snippet)
            ]

        case .swift:
            return [
                ("struct View", "struct $0: View {\n    var body: some View {\n        Text(\"Hello\")\n    }\n}", "SwiftUI View", .snippet),
                ("@main App", "@main\nstruct $0App: App {\n    var body: some Scene {\n        WindowGroup {\n            ContentView()\n        }\n    }\n}", "SwiftUI @main App Entry", .snippet),
                ("Package(xtool)", "// swift-tools-version: 5.10\nimport PackageDescription\n\nlet package = Package(\n    name: \"$0\",\n    platforms: [.iOS(.v17)],\n    products: [\n        .library(name: \"$0\", targets: [\"$0\"])\n    ],\n    targets: [\n        .target(name: \"$0\")\n    ]\n)", "xtool Package.swift Manifest", .snippet),
                (".library", ".library(name: \"$0\", targets: [\"$0\"])", "SwiftPM Library Product (xtool App)", .function),
                (".target", ".target(name: \"$0\")", "SwiftPM Source Target", .function),
                (".package(url:)", ".package(url: \"$0\", from: \"1.0.0\")", "SwiftPM Remote Dependency", .function),
                ("func", "func $0() {\n    \n}", "Function", .snippet),
                ("guard let", "guard let $0 else { return }", "Unwrap Guard", .snippet),
                ("Task", "Task {\n    $0\n}", "Async Task", .snippet),
                ("@Published", "@Published var $0", "Combine Property", .property),
                ("@State", "@State private var $0", "SwiftUI State", .property),
                ("print", "print($0)", "Console Output", .function)
            ]

        case .html, .vue, .svelte, .astro:
            return [
                ("!", "<!DOCTYPE html>\n<html lang=\"vi\">\n<head>\n  <meta charset=\"UTF-8\" />\n  <meta name=\"viewport\" content=\"width=device-width, initial-scale=1.0\" />\n  <title>$0</title>\n</head>\n<body>\n  \n</body>\n</html>", "HTML5 Skeleton", .emmet),
                ("div", "<div class=\"$0\"></div>", "HTML Container", .emmet),
                ("p", "<p>$0</p>", "Paragraph", .emmet),
                ("span", "<span>$0</span>", "Inline Span", .emmet),
                ("h1", "<h1>$0</h1>", "Heading 1", .emmet),
                ("h2", "<h2>$0</h2>", "Heading 2", .emmet),
                ("section", "<section>$0</section>", "HTML Section", .emmet),
                ("main", "<main>$0</main>", "HTML Main", .emmet),
                ("header", "<header>$0</header>", "HTML Header", .emmet),
                ("nav", "<nav>$0</nav>", "Navigation", .emmet),
                ("footer", "<footer>$0</footer>", "HTML Footer", .emmet),
                ("button", "<button type=\"button\">$0</button>", "HTML Button", .emmet),
                ("input", "<input type=\"text\" placeholder=\"$0\" />", "HTML Input", .emmet),
                ("form", "<form action=\"$0\" method=\"POST\">\n  \n</form>", "HTML Form", .emmet),
                ("label", "<label for=\"$0\"></label>", "Form Label", .emmet),
                ("ul", "<ul>\n  <li>$0</li>\n</ul>", "Unordered List", .emmet),
                ("li", "<li>$0</li>", "List Item", .emmet),
                ("a href", "<a href=\"$0\"></a>", "Anchor Link", .emmet),
                ("img", "<img src=\"$0\" alt=\"\" />", "Image Element", .emmet),
                ("script", "<script>\n  $0\n</script>", "Inline Script", .emmet),
                ("style", "<style>\n  $0\n</style>", "Inline CSS", .emmet),
                ("link css", "<link rel=\"stylesheet\" href=\"$0style.css\" />", "Stylesheet Link", .emmet)
            ]

        case .css, .scss:
            return [
                ("display: flex", "display: flex;\nalign-items: center;\njustify-content: $0center;", "Flexbox Center", .snippet),
                ("display: grid", "display: grid;\ngrid-template-columns: repeat($0, 1fr);\ngap: 16px;", "CSS Grid", .snippet),
                ("background", "background: $0;", "Background", .property),
                ("background-color", "background-color: $0;", "Background Color", .property),
                ("color", "color: $0;", "Text Color", .property),
                ("padding", "padding: $0px;", "Inner Spacing", .property),
                ("margin", "margin: $0px;", "Outer Spacing", .property),
                ("gap", "gap: $0px;", "Flex/Grid Gap", .property),
                ("width", "width: $0;", "Width", .property),
                ("height", "height: $0;", "Height", .property),
                ("border", "border: 1px solid $0;", "Border", .property),
                ("border-radius", "border-radius: $0px;", "Rounded Corners", .property),
                ("box-shadow", "box-shadow: 0 10px 30px rgba(0, 0, 0, $00.25);", "Drop Shadow", .property),
                ("font-size", "font-size: $0px;", "Font Size", .property),
                ("font-weight", "font-weight: $0600;", "Font Weight", .property),
                ("position", "position: $0relative;", "CSS Position", .property),
                ("transition", "transition: all $00.2s ease;", "Smooth Transition", .property),
                ("transform", "transform: $0;", "Transform", .property),
                ("cursor", "cursor: $0pointer;", "Cursor Style", .property),
                ("justify-content", "justify-content: $0center;", "Main Axis Align", .property),
                ("align-items", "align-items: $0center;", "Cross Axis Align", .property),
                ("@media", "@media (max-width: $0768px) {\n  \n}", "Responsive Breakpoint", .snippet),
                ("@keyframes", "@keyframes $0fadeIn {\n  from { opacity: 0; }\n  to { opacity: 1; }\n}", "CSS Animation", .snippet)
            ]

        case .sql:
            return [
                ("SELECT", "SELECT $0 FROM ;", "Query Rows", .keyword),
                ("CREATE TABLE", "CREATE TABLE $0 (\n  id INTEGER PRIMARY KEY,\n  created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP\n);", "Table DDL", .snippet),
                ("INSERT INTO", "INSERT INTO $0 () VALUES ();", "Insert Row", .snippet),
                ("UPDATE", "UPDATE $0 SET  WHERE id = ;", "Update Row", .snippet),
                ("LEFT JOIN", "LEFT JOIN $0 ON ", "Join Clause", .keyword),
                ("GROUP BY", "GROUP BY $0 ORDER BY ", "Aggregation", .keyword)
            ]

        case .yaml:
            return [
                ("xtool.yml", "version: 1\nbundleID: com.dev.$0\nproduct: $0\ninfoPath: Info.plist", "xtool Manifest Skeleton", .snippet),
                ("version: 1", "version: 1", "xtool Schema Version", .property),
                ("bundleID:", "bundleID: com.dev.$0", "iOS App Bundle Identifier", .property),
                ("product:", "product: $0", "Primary .library Product in Package.swift", .property),
                ("infoPath:", "infoPath: Info.plist", "Custom Info.plist Path", .property),
                ("entitlementsPath:", "entitlementsPath: $0.entitlements", "App Entitlements Path", .property),
                ("resources:", "resources:\n  - path: $0", "Bundle Resources", .snippet),
                ("extensions:", "extensions:\n  - product: $0Extension\n    infoPath: $0Extension-Info.plist", "App Extension (Widget/Share)", .snippet)
            ]

        case .php, .ruby, .lua, .shell, .dockerfile, .hcl:
            return [
                ("function", language == .ruby ? "def $0\n  \nend" : "function $0()\n  \nend", "Function Block", .snippet),
                ("if", "if $0\n  \nend", "Conditional", .keyword),
                ("echo", "echo \"$0\"", "Print Output", .function)
            ]

        default:
            return [
                ("function", "function $0() {\n  \n}", "Function", .snippet),
                ("return", "return $0", "Return", .keyword)
            ]
        }
    }
}
