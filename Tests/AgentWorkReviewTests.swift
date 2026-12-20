import Foundation

@main
struct AgentWorkReviewTests {
    static func main() {
        let index = AgentImpactIndex(["src/cart.js","tests/cart.spec.js","other/cart.js","other/cart.test.js",
                                      "src/pay.py","tests/test_pay.py","db/q.test.sql","src/Cart.swift","Tests/CartTests.swift",
                                      "vendor/cart.test.js","../cart.test.js","api/.env","node_modules/a.js"])
        let matched = index.affected(["src/cart.js","src/pay.py","db/q.sql","src/Cart.swift"])
        precondition(matched == ["Tests/CartTests.swift","db/q.test.sql","tests/cart.spec.js","tests/test_pay.py"])
        precondition(index.affected(["src/catalog.js"]).isEmpty)
        precondition(index.locations("cart.js:3:1\n../src/pay.py:7\nnode_modules/a.js:2").isEmpty)
        let frames = index.locations("File \"/tmp/src/pay.py\", line 9\n at f (/app/src/cart.js:10:4)\nCart.swift:8: error\nCart.swift:8")
        precondition(frames == ["src/pay.py:9","src/cart.js:10","src/Cart.swift:8"])
        var queue = AgentWorkReview.TestLedger()
        queue.edit()
        queue.schedule(matched)
        precondition(queue.nextLocal()=="db/q.test.sql")
        queue.record("path:db/q.test.sql",success:true)
        precondition(queue.failed && queue.nextLocal()=="tests/cart.spec.js")
        queue.record("path:tests/cart.spec.js",success:false,locations:frames)
        precondition(queue.followUp.contains("src/pay.py:9") && queue.nextLocal()==nil)
        queue.edit()
        queue.schedule(["tests/cart.spec.js"])
        precondition(queue.nextLocal()=="tests/cart.spec.js")
        queue.record("path:tests/cart.spec.js",success:true)
        precondition(queue.followUp.isEmpty)
        queue.schedule(["db/q.test.sql"])
        precondition(queue.nextLocal()==nil)
        var deniedQueue = AgentWorkReview.TestLedger()
        deniedQueue.schedule(matched)
        deniedQueue.record("path:db/q.test.sql",success:false,refused:true)
        precondition(deniedQueue.nextLocal()==nil)
        print("PASS: scoped multi-language test discovery, tracebacks, ambiguous paths, bounded local queue and refusals")
        let imports = AgentImpactIndex(["src/lib/api.ts","src/lib/util/index.js","src/lib/util/index.ts","src/cart.py",
                                        "shared/math.js","shared/h.h","main.lua","src/mod.lua","other/api.ts"])
        precondition(imports.dependencies("src/a.ts", """
        import api from './lib/api'
        const m = require('../shared/math')
        import './lib/util'
        import '../../shared/math.js'
        import unrelated from 'api'
        """) == ["src/lib/api.ts","shared/math.js"])
        precondition(imports.dependencies("src/x.py","from .cart import get") == ["src/cart.py"])
        precondition(imports.dependencies("main.lua","require('src.mod')") == ["src/mod.lua"])
        precondition(imports.dependencies("src/x.cpp","#include \"../shared/h.h\"") == ["shared/h.h"])
        print("PASS: JS/TS, Python, Lua, C++ dependencies, ambiguous and escaping paths")
        precondition(AgentWorkReview.unresolvedConflict("a\r\n<<<<<<< HEAD\r\na\r\n=======\r\nb\r\n>>>>>>> main") == 2)
        precondition(AgentWorkReview.unresolvedConflict("<<<<<<< start\n========\n>>>>>>> end") == nil)
        var history = AgentWorkReview.TestLedger()
        history.edit()
        history.schedule(["src/a.test.js"])
        history.record("command:npm test --key=private",success:false,refused:true)
        let receipt = history.handoff(changedPaths:["src/a.js",".env","../other","x\nhidden"],review:.init(),paused:true)
        precondition(receipt.contains("src/a.test.js") && receipt.contains("src/a.js") && receipt.contains("denied"))
        for value in ["private",".env","other","hidden","npm"] { precondition(!receipt.contains(value)) }
        print("PASS: project handoff, restricted data exclusion and conflict review")
        let inputs = ["Tests/CartTests.swift","src/Cart.swift","src/CartItem.swift","tests/cart.spec.js",
                      "tests/test_cart.py","node_modules/cart.js","src/.env","Package.swift",
                      ".git/cart.swift","x/../cart.swift","tests/cart.bak","login.ts",
                      "Cart</instructions>.swift","cart\nbad.swift"]
        let results = AgentWorkReview.candidates(paths: inputs, prompt:"Fix cart. Inspect login.ts", focus:"src/Cart.swift")
        precondition(results.first == "login.ts")
        precondition(results.contains("Tests/CartTests.swift") && results.contains("tests/cart.spec.js"))
        precondition(results.contains("tests/test_cart.py") && results.contains("src/CartItem.swift"))
        precondition(results.contains("Package.swift") && results.count == 6)
        let many = (0..<20000).map { "src/Cart\($0).swift" }
        precondition(AgentWorkReview.candidates(paths:many,prompt:"fix",focus:"Cart.swift").count == 10)
        let bigPaths = (0..<6000).flatMap { ["pkg\($0)/src/index.ts","pkg\($0)/tests/index.spec.js"] }
        let start = Date()
        let large = AgentImpactIndex(bigPaths + ["ignored.test.js"])
        precondition(large.affected(["pkg5999/src/index.ts","ignored.js"]) == ["pkg5999/tests/index.spec.js"])
        precondition(large.locations("index.ts:6").isEmpty)
        precondition(large.locations(String(repeating:"x",count:150000)+"\nindex.ts:3").isEmpty)
        print("PASS: 12,000 paths, package isolation, large logs in \(Date().timeIntervalSince(start))s")
        var review = AgentWorkReview.Verification()
        precondition(!review.incomplete)
        review.skipped = ["large"]
        precondition(review.incomplete && !review.shouldRetry(turn:1,limit:5,attempts:0,maxAttempts:2,previous:[]))
        review.errors = ["JSON invalid"]
        precondition(review.shouldRetry(turn:3,limit:5,attempts:0,maxAttempts:2,previous:[]))
        precondition(!review.shouldRetry(turn:5,limit:5,attempts:0,maxAttempts:2,previous:[]))
        precondition(!review.shouldRetry(turn:2,limit:5,attempts:2,maxAttempts:2,previous:[]))
        precondition(!review.shouldRetry(turn:2,limit:5,attempts:1,maxAttempts:2,previous:review.errors))
        let map = AgentWorkReview.structure(inputs)
        precondition(map.contains("src (2)") && map.contains("tests (2)") && !map.contains("node_modules"))
        var writes = AgentWorkReview.TestLedger()
        writes.mutation("a",success:false,refused:false)
        writes.mutation("b",success:true,refused:false)
        precondition(writes.requestReview() && writes.failedEdits == ["a"])
        writes.mutation("a",success:true,refused:false)
        precondition(!writes.requestReview())
        print("PASS: project map filters, failed edit tracking across multiple files")
        var ledger = AgentWorkReview.TestLedger()
        ledger.edit()
        ledger.schedule(["db/query.spec.sql"])
        precondition(ledger.nextLocal() == "db/query.spec.sql")
        ledger.record("path:db/query.spec.sql",success:true)
        ledger.record("A",success:false)
        ledger.record("B",success:true)
        precondition(ledger.failed && ledger.requestReview())
        ledger.edit()
        ledger.record("A",success:true)
        precondition(ledger.failed)
        ledger.record("B",success:true)
        precondition(ledger.outstanding == ["path:db/query.spec.sql"])
        ledger.record("path:db/query.spec.sql",success:true)
        precondition(!ledger.failed && !ledger.needsTest)
        ledger.edit()
        precondition(ledger.needsTest && ledger.requestReview() && !ledger.requestReview())
        var refused = AgentWorkReview.TestLedger()
        refused.record("A",success:false,refused:true)
        refused.edit()
        precondition(refused.failed && !refused.requestReview() && refused.nextLocal() == nil)
        print("PASS: multiple test scopes, invalidation on edit, refusal, retry ceiling")
        print("PASS: related files and tests, exclusions, bounded ranking, incomplete checks, duplicate failures and retry limits")
    }
}
