import Foundation
import JavaScriptCore

@main
enum CommonJSRuntimeTests {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("3012-jsc-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "module.exports = (a,b) => a+b;".write(to: root.appendingPathComponent("sum.js"), atomically: true, encoding: .utf8)
        try "{\"value\":\"Tiếng Việt 🙂\"}".write(to: root.appendingPathComponent("data.json"), atomically: true, encoding: .utf8)
        let resolver = CommonJSModuleResolver(root: root)
        let context = JSContext()!
        var failure: String?
        context.exceptionHandler = { _, exception in failure = exception?.toString() ?? "JS failed" }
        let bridge: @convention(block) (String, String) -> String = { name, parent in
            do {
                return String(decoding: try JSONEncoder().encode(resolver.resolve(name, from: parent)), as: UTF8.self)
            } catch {
                return String(decoding: try! JSONSerialization.data(withJSONObject: ["error": error.localizedDescription]), as: UTF8.self)
            }
        }
        context.setObject(bridge, forKeyedSubscript: "__3012ResolveModule" as NSString)
        let loader = try String(contentsOfFile: "Sources/Resources/JavaScript/commonjs_loader.js", encoding: .utf8)
        context.evaluateScript(loader)
        let script = "if (require('./sum')(20,22) !== 42) throw Error('sum'); if (require('./data.json').value !== 'Tiếng Việt 🙂') throw Error('json'); module.exports = 42;"
        _ = context.objectForKeyedSubscript("__3012RunCommonJS")?.call(withArguments: [script, "main.js"])
        precondition(failure == nil, failure ?? "")
        precondition(context.evaluateScript("module.exports")?.toInt32() == 42)
        _ = context.evaluateScript("require('fs')")
        precondition(failure?.contains("Node") == true)
        print("JavaScriptCore CommonJS bridge passed: real Swift file resolution, JS/JSON execution and Node-only error.")
    }
}
