import Foundation

public enum MarketplaceItemKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case theme
    case skill
    case template

    public var id: String { rawValue }
}

public struct MarketplaceTemplateFile: Codable, Equatable, Sendable {
    public let relativePath: String
    public let content: String

    public init(relativePath: String, content: String) {
        self.relativePath = relativePath
        self.content = content
    }
}

public struct MarketplaceCatalogItem: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let kind: MarketplaceItemKind
    public let name: String
    public let author: String
    public let version: String
    public let summary: String
    public let tags: [String]
    public let accentHex: String?
    public let skillMarkdown: String?
    public let templateFiles: [MarketplaceTemplateFile]
    public let homepageURL: String?

    public init(
        id: String,
        kind: MarketplaceItemKind,
        name: String,
        author: String,
        version: String,
        summary: String,
        tags: [String] = [],
        accentHex: String? = nil,
        skillMarkdown: String? = nil,
        templateFiles: [MarketplaceTemplateFile] = [],
        homepageURL: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.author = author
        self.version = version
        self.summary = summary
        self.tags = tags
        self.accentHex = accentHex
        self.skillMarkdown = skillMarkdown
        self.templateFiles = templateFiles
        self.homepageURL = homepageURL
    }
}

public enum CommunityMarketplaceCore {
    public static let maxCatalogJSONBytes: Int = 1024 * 1024
    public static let maxFilesPerTemplate: Int = 20
    public static let maxTemplateFileBytes: Int = 256 * 1024
    public static let maxSkillMarkdownBytes: Int = 64 * 1024

    public static let blockedInstallComponents: Set<String> = [
        ".git", ".ssh", ".aws", ".3012", ".3012meta", ".externalmirror"
    ]

    public static let builtInCatalog: [MarketplaceCatalogItem] = [
        // 4 Community Themes
        MarketplaceCatalogItem(
            id: "theme-cyber-mint",
            kind: .theme,
            name: "Cyber Mint Accent",
            author: "3012 Community",
            version: "1.0.0",
            summary: "High-contrast emerald-mint IDE accent built for OLED dark mode clarity.",
            tags: ["theme", "dark", "mint", "oled"],
            accentHex: "#10B981",
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),
        MarketplaceCatalogItem(
            id: "theme-solar-amber",
            kind: .theme,
            name: "Solar Amber Accent",
            author: "3012 Community",
            version: "1.0.0",
            summary: "Warm amber syntax focus accent inspired by retro CRT terminals and Gruvbox.",
            tags: ["theme", "amber", "warm", "terminal"],
            accentHex: "#F59E0B",
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),
        MarketplaceCatalogItem(
            id: "theme-electric-violet",
            kind: .theme,
            name: "Electric Violet Accent",
            author: "3012 Community",
            version: "1.0.0",
            summary: "Vibrant violet IDE chrome accent tuned for Dracula and Tokyo Night palettes.",
            tags: ["theme", "violet", "purple", "dracula"],
            accentHex: "#8B5CF6",
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),
        MarketplaceCatalogItem(
            id: "theme-ocean-cyan",
            kind: .theme,
            name: "Ocean Cyan Accent",
            author: "3012 Community",
            version: "1.0.0",
            summary: "Crisp electric cyan highlight designed for long late-night Swift & Python sessions.",
            tags: ["theme", "cyan", "ocean", "minimal"],
            accentHex: "#06B6D4",
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),

        // 4 Community AI Skills
        MarketplaceCatalogItem(
            id: "skill-swift-concurrency",
            kind: .skill,
            name: "Swift Concurrency Reviewer",
            author: "3012 Community",
            version: "1.1.0",
            summary: "Audits MainActor isolation, Task cancellation, Sendable safety, and race conditions.",
            tags: ["swift", "concurrency", "ios", "audit"],
            skillMarkdown: """
            # Swift Concurrency Reviewer

            Review Swift async/await code with strict Swift 5.10 & iOS 15.0+ discipline:
            - Verify `@MainActor` isolation on UI state mutations and `ObservableObject` updates.
            - Ensure every spawned `Task` handle is cancelled on view disappear or workspace switch.
            - Check monotonic run IDs so stale async results never overwrite newer UI state.
            - Confirm `Sendable` conformance on cross-actor envelopes and avoid blocking the main thread with disk/network I/O.
            - Suggest minimal, atomic diffs with clear explanations.
            """,
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),
        MarketplaceCatalogItem(
            id: "skill-api-hardening",
            kind: .skill,
            name: "REST API Security Auditor",
            author: "3012 Community",
            version: "1.0.0",
            summary: "Checks SSRF defenses, auth boundaries, payload caps, injection vectors, and secret hygiene.",
            tags: ["security", "api", "ssrf", "backend"],
            skillMarkdown: """
            # REST API Security Auditor

            Inspect HTTP clients, endpoints, and webhooks for real-world vulnerabilities:
            - Enforce strict HTTPS, reject private/loopback/link-local hosts, and sanitize redirects (strip Authorization/Cookie across hosts).
            - Bound request and response bodies to prevent OOM DoS.
            - Verify parameterized SQL queries, path traversal guards, and strict input length/character validation.
            - Flag any hardcoded keys, tokens, or secrets logged in plaintext.
            """,
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),
        MarketplaceCatalogItem(
            id: "skill-sql-tuning",
            kind: .skill,
            name: "SQL Query & Index Optimizer",
            author: "3012 Community",
            version: "1.0.0",
            summary: "Analyzes SQLite/PostgreSQL/MySQL queries, eliminates N+1 scans, and recommends composite indexes.",
            tags: ["sql", "postgres", "sqlite", "performance"],
            skillMarkdown: """
            # SQL Query & Index Optimizer

            Optimize database schemas and queries without changing business semantics:
            - Identify full table scans, unindexed foreign keys, and non-sargable `WHERE` predicates.
            - Recommend minimal composite indexes ordered by equality columns before range columns.
            - Rewrite correlated subqueries or N+1 loops into set-based joins or CTEs.
            - Always include `EXPLAIN QUERY PLAN` / `EXPLAIN ANALYZE` verification commands.
            """,
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),
        MarketplaceCatalogItem(
            id: "skill-release-notes",
            kind: .skill,
            name: "Release Notes & SemVer Drafter",
            author: "3012 Community",
            version: "1.0.0",
            summary: "Turns git commits and diffs into structured Keep-a-Changelog release notes and migration steps.",
            tags: ["git", "changelog", "semver", "docs"],
            skillMarkdown: """
            # Release Notes & SemVer Drafter

            Synthesize commit history and diffs into clean public release notes:
            - Group items under Added, Changed, Fixed, and Security headings.
            - Recommend the next SemVer bump (MAJOR / MINOR / PATCH) with concrete rationale.
            - Call out breaking changes, schema migrations, and upgrade instructions clearly.
            - Keep descriptions concise, user-focused, and free of internal secrets.
            """,
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),

        // 4 Starter Templates
        MarketplaceCatalogItem(
            id: "template-fastapi-service",
            kind: .template,
            name: "FastAPI Microservice",
            author: "3012 Community",
            version: "1.0.0",
            summary: "Production-structured Python FastAPI API with health checks, Pydantic validation, and pytest test.",
            tags: ["python", "fastapi", "api", "backend"],
            templateFiles: [
                MarketplaceTemplateFile(
                    relativePath: "main.py",
                    content: """
                    from fastapi import FastAPI
                    from pydantic import BaseModel, Field

                    app = FastAPI(title="3012 FastAPI Starter", version="1.0.0")


                    class ItemCreate(BaseModel):
                        name: str = Field(..., min_length=1, max_length=120)
                        completed: bool = False


                    ITEMS: list[dict] = []


                    @app.get("/health")
                    def health() -> dict:
                        return {"status": "ok", "count": len(ITEMS)}


                    @app.get("/items")
                    def list_items() -> dict:
                        return {"items": ITEMS}


                    @app.post("/items", status_code=201)
                    def create_item(item: ItemCreate) -> dict:
                        entry = {"id": len(ITEMS) + 1, "name": item.name, "completed": item.completed}
                        ITEMS.append(entry)
                        return entry
                    """
                ),
                MarketplaceTemplateFile(
                    relativePath: "requirements.txt",
                    content: """
                    fastapi==0.115.6
                    uvicorn[standard]==0.32.1
                    pydantic==2.10.3
                    """
                ),
                MarketplaceTemplateFile(
                    relativePath: "README.md",
                    content: """
                    # FastAPI Microservice Starter

                    Generated from 3012 Community Marketplace.

                    ## Run Locally or in Cloud Linux Sandbox
                    ```bash
                    pip install -r requirements.txt
                    uvicorn main:app --reload --port 8000
                    ```
                    """
                )
            ],
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),
        MarketplaceCatalogItem(
            id: "template-vite-vanilla-web",
            kind: .template,
            name: "Vite / Vanilla Web Starter",
            author: "3012 Community",
            version: "1.0.0",
            summary: "Zero-build responsive HTML/CSS/ES6 starter ready for 3012 Built-in Live Server hot reload.",
            tags: ["web", "html", "css", "javascript", "vite"],
            templateFiles: [
                MarketplaceTemplateFile(
                    relativePath: "index.html",
                    content: """
                    <!DOCTYPE html>
                    <html lang="en">
                    <head>
                      <meta charset="UTF-8" />
                      <meta name="viewport" content="width=device-width, initial-scale=1.0" />
                      <title>3012 Web Starter</title>
                      <link rel="stylesheet" href="styles.css" />
                    </head>
                    <body>
                      <main class="card">
                        <span class="badge">3012 Live Server Ready</span>
                        <h1>Build Fast on iOS</h1>
                        <p>Edit <code>app.js</code> or <code>styles.css</code> to preview instant hot reloads.</p>
                        <button id="counter-btn" type="button">Clicks: 0</button>
                      </main>
                      <script type="module" src="app.js"></script>
                    </body>
                    </html>
                    """
                ),
                MarketplaceTemplateFile(
                    relativePath: "styles.css",
                    content: """
                    :root {
                      color-scheme: dark;
                      --bg: #0b1020;
                      --surface: #141c33;
                      --accent: #38bdf8;
                      --text: #e2e8f0;
                    }
                    * { box-sizing: border-box; }
                    body {
                      margin: 0;
                      min-height: 100vh;
                      display: grid;
                      place-items: center;
                      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
                      background: radial-gradient(circle at top, #172554, var(--bg));
                      color: var(--text);
                      padding: 24px;
                    }
                    .card {
                      width: min(460px, 100%);
                      background: var(--surface);
                      border: 1px solid rgba(255, 255, 255, 0.12);
                      border-radius: 16px;
                      padding: 28px;
                    }
                    .badge {
                      display: inline-block;
                      font-size: 12px;
                      font-weight: 700;
                      color: var(--accent);
                      background: rgba(56, 189, 248, 0.14);
                      padding: 4px 10px;
                      border-radius: 999px;
                    }
                    button {
                      margin-top: 12px;
                      background: var(--accent);
                      color: #082f49;
                      border: none;
                      border-radius: 10px;
                      padding: 10px 18px;
                      font-weight: 700;
                      cursor: pointer;
                    }
                    """
                ),
                MarketplaceTemplateFile(
                    relativePath: "app.js",
                    content: """
                    let clicks = 0;
                    const button = document.getElementById("counter-btn");
                    if (button) {
                      button.addEventListener("click", () => {
                        clicks += 1;
                        button.textContent = `Clicks: ${clicks}`;
                      });
                    }
                    """
                ),
                MarketplaceTemplateFile(
                    relativePath: "README.md",
                    content: """
                    # Vite / Vanilla Web Starter

                    Open `index.html` in 3012 IDE and start Live Server (`localhost:5500`) for instant preview.
                    """
                )
            ],
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),
        MarketplaceCatalogItem(
            id: "template-cpp20-cp",
            kind: .template,
            name: "C++20 CP Starter",
            author: "3012 Community",
            version: "1.0.0",
            summary: "Fast I/O C++20 competitive programming template with Makefile and sample test input.",
            tags: ["cpp", "c++20", "algorithms", "competitive"],
            templateFiles: [
                MarketplaceTemplateFile(
                    relativePath: "main.cpp",
                    content: """
                    #include <algorithm>
                    #include <iostream>
                    #include <vector>

                    int main() {
                        std::ios::sync_with_stdio(false);
                        std::cin.tie(nullptr);

                        int n = 0;
                        if (!(std::cin >> n) || n < 0) {
                            return 0;
                        }
                        std::vector<long long> values(static_cast<size_t>(n));
                        long long sum = 0;
                        for (int i = 0; i < n; ++i) {
                            std::cin >> values[static_cast<size_t>(i)];
                            sum += values[static_cast<size_t>(i)];
                        }
                        std::sort(values.begin(), values.end());
                        std::cout << "count=" << n << " sum=" << sum << "\\n";
                        return 0;
                    }
                    """
                ),
                MarketplaceTemplateFile(
                    relativePath: "Makefile",
                    content: """
                    CXX ?= g++
                    CXXFLAGS ?= -std=c++20 -O2 -Wall -Wextra

                    all: main

                    main: main.cpp
                    \t$(CXX) $(CXXFLAGS) main.cpp -o main

                    run: main
                    \t./main < input.txt

                    clean:
                    \trm -f main
                    """
                ),
                MarketplaceTemplateFile(
                    relativePath: "input.txt",
                    content: """
                    5
                    10 3 7 2 8
                    """
                ),
                MarketplaceTemplateFile(
                    relativePath: "README.md",
                    content: """
                    # C++20 Competitive Programming Starter

                    Compile and test via `make run` on your VPS or Cloud Linux Sandbox.
                    """
                )
            ],
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),
        MarketplaceCatalogItem(
            id: "template-node-rest-api",
            kind: .template,
            name: "Node REST API Starter",
            author: "3012 Community",
            version: "1.0.0",
            summary: "Zero-dependency Node.js 22 HTTP JSON REST API with health endpoint and structured routing.",
            tags: ["nodejs", "javascript", "rest", "api"],
            templateFiles: [
                MarketplaceTemplateFile(
                    relativePath: "server.js",
                    content: """
                    import http from "node:http";

                    const PORT = Number(process.env.PORT || 3000);
                    const tasks = [{ id: 1, title: "Ship from 3012 IDE", done: false }];

                    function sendJSON(res, status, payload) {
                      const body = JSON.stringify(payload);
                      res.writeHead(status, {
                        "Content-Type": "application/json; charset=utf-8",
                        "Content-Length": Buffer.byteLength(body),
                      });
                      res.end(body);
                    }

                    const server = http.createServer((req, res) => {
                      const url = new URL(req.url || "/", `http://${req.headers.host || "localhost"}`);
                      if (req.method === "GET" && url.pathname === "/health") {
                        return sendJSON(res, 200, { status: "ok", uptimeSeconds: Math.floor(process.uptime()) });
                      }
                      if (req.method === "GET" && url.pathname === "/tasks") {
                        return sendJSON(res, 200, { tasks });
                      }
                      return sendJSON(res, 404, { error: "Not found" });
                    });

                    server.listen(PORT, "127.0.0.1", () => {
                      console.log(`Node REST API listening on http://127.0.0.1:${PORT}`);
                    });
                    """
                ),
                MarketplaceTemplateFile(
                    relativePath: "package.json",
                    content: """
                    {
                      "name": "3012-node-rest-starter",
                      "version": "1.0.0",
                      "type": "module",
                      "scripts": {
                        "start": "node server.js"
                      }
                    }
                    """
                ),
                MarketplaceTemplateFile(
                    relativePath: "README.md",
                    content: """
                    # Node REST API Starter

                    Zero-dependency ESM REST server for Node.js 22+.

                    ```bash
                    npm start
                    ```
                    """
                )
            ],
            homepageURL: "https://github.com/userlethekhoi/3012"
        )
    ]

    public static func isValidHexColor(_ raw: String) -> Bool {
        guard raw.count == 7, raw.hasPrefix("#") else { return false }
        for scalar in raw.dropFirst().unicodeScalars {
            if !ecosystemIsASCIIHexDigit(scalar.value) {
                return false
            }
        }
        return true
    }

    public static func isAllowedInstallRelativePath(_ rawPath: String) -> Bool {
        guard !rawPath.isEmpty,
              !ecosystemContainsControlOrNewline(rawPath),
              rawPath.trimmingCharacters(in: .whitespacesAndNewlines) == rawPath,
              AgentFilePatchEngine.isSafeRelativePath(rawPath),
              !AgentContextSecretGuard.isSensitivePath(rawPath) else {
            return false
        }
        let cleaned = rawPath.hasPrefix("./") ? String(rawPath.dropFirst(2)) : rawPath
        let components = cleaned.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty else { return false }
        for part in components {
            let lower = part.lowercased()
            if part.isEmpty || part == "." || part == ".." {
                return false
            }
            if blockedInstallComponents.contains(lower) || lower.hasPrefix(".env") {
                return false
            }
        }
        return true
    }

    public static func isValidTemplateFolderName(_ rawName: String) -> Bool {
        guard !rawName.isEmpty,
              rawName.count <= 64,
              !rawName.hasPrefix("."),
              !rawName.hasPrefix("-"),
              !rawName.contains("..") else {
            return false
        }
        for scalar in rawName.unicodeScalars {
            let v = scalar.value
            if ecosystemIsASCIIAlphaNum(v) || v == 46 || v == 95 || v == 45 { // . _ -
                continue
            }
            return false
        }
        let lower = rawName.lowercased()
        guard !blockedInstallComponents.contains(lower),
              !lower.hasPrefix(".env"),
              !AgentContextSecretGuard.isSensitivePath(rawName) else {
            return false
        }
        return true
    }

    public static func parseRemoteCatalogJSON(_ data: Data) -> [MarketplaceCatalogItem]? {
        guard !data.isEmpty,
              data.count <= maxCatalogJSONBytes,
              let json = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }

        let rawEntries: [[String: Any]]
        if let arr = json as? [[String: Any]] {
            rawEntries = arr
        } else if let dict = json as? [String: Any] {
            if let items = dict["items"] as? [[String: Any]] {
                rawEntries = items
            } else if let catalog = dict["catalog"] as? [[String: Any]] {
                rawEntries = catalog
            } else {
                return nil
            }
        } else {
            return nil
        }

        var parsed: [MarketplaceCatalogItem] = []
        var usedIDsLower: Set<String> = []

        for entry in rawEntries {
            if parsed.count >= 200 { break }
            guard let rawID = (entry["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawID.isEmpty,
                  rawID.count <= 96,
                  !ecosystemContainsControlOrNewline(rawID),
                  let rawKind = (entry["kind"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  let kind = MarketplaceItemKind(rawValue: rawKind),
                  let rawName = (entry["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawName.isEmpty,
                  rawName.count <= 120,
                  !ecosystemContainsControlOrNewline(rawName),
                  let rawSummary = (entry["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawSummary.isEmpty,
                  rawSummary.count <= 400,
                  !ecosystemContainsControlOrNewline(rawSummary) else {
                continue
            }

            let rawAuthor = ((entry["author"] as? String) ?? "Community").trimmingCharacters(in: .whitespacesAndNewlines)
            let author = (!rawAuthor.isEmpty && rawAuthor.count <= 80 && !ecosystemContainsControlOrNewline(rawAuthor)) ? rawAuthor : "Community"

            let rawVersion = ((entry["version"] as? String) ?? "1.0.0").trimmingCharacters(in: .whitespacesAndNewlines)
            let version = (!rawVersion.isEmpty && rawVersion.count <= 32 && !ecosystemContainsControlOrNewline(rawVersion)) ? rawVersion : "1.0.0"

            var tags: [String] = []
            var seenTags: Set<String> = []
            if let rawTags = entry["tags"] as? [String] {
                for t in rawTags {
                    if tags.count >= 12 { break }
                    let cleanTag = t.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleanTag.isEmpty && cleanTag.count <= 32 && !ecosystemContainsControlOrNewline(cleanTag) {
                        if seenTags.insert(cleanTag.lowercased()).inserted {
                            tags.append(cleanTag)
                        }
                    }
                }
            }

            let rawHex = ((entry["accentHex"] as? String) ?? (entry["accent_hex"] as? String))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let validAccentHex: String?
            if let candidateHex = rawHex, isValidHexColor(candidateHex) {
                validAccentHex = candidateHex.uppercased()
            } else {
                validAccentHex = nil
            }

            let rawSkill = (entry["skillMarkdown"] as? String) ?? (entry["skill_markdown"] as? String)
            let validSkillMarkdown: String?
            if let skillText = rawSkill,
               !skillText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               skillText.utf8.count <= maxSkillMarkdownBytes,
               !skillText.contains("\0") {
                validSkillMarkdown = skillText
            } else {
                validSkillMarkdown = nil
            }

            var validFiles: [MarketplaceTemplateFile] = []
            var seenFilePathsLower: Set<String> = []
            var acceptedNormalizedPaths: [String] = []
            let rawFileDicts = (entry["templateFiles"] as? [[String: Any]])
                ?? (entry["template_files"] as? [[String: Any]])
                ?? []
            for fileDict in rawFileDicts {
                if validFiles.count >= maxFilesPerTemplate { break }
                guard let rawPath = (fileDict["relativePath"] as? String)
                        ?? (fileDict["relative_path"] as? String)
                        ?? (fileDict["path"] as? String),
                      let content = fileDict["content"] as? String,
                      isAllowedInstallRelativePath(rawPath),
                      content.utf8.count <= maxTemplateFileBytes,
                      !content.contains("\0") else {
                    continue
                }
                let cleanedPath = rawPath.hasPrefix("./") ? String(rawPath.dropFirst(2)) : rawPath
                let lowerPath = cleanedPath.lowercased()
                guard !seenFilePathsLower.contains(lowerPath) else { continue }
                let candidatePaths = acceptedNormalizedPaths + [cleanedPath]
                guard !hasFileVsDirectoryCollision(normalizedPaths: candidatePaths) else { continue }
                seenFilePathsLower.insert(lowerPath)
                acceptedNormalizedPaths.append(cleanedPath)
                validFiles.append(MarketplaceTemplateFile(relativePath: cleanedPath, content: content))
            }

            let rawHomepage = ((entry["homepageURL"] as? String) ?? (entry["homepage_url"] as? String))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let validHomepage: String?
            if let candidateURL = rawHomepage, ecosystemIsSafePublicHTTPSURL(candidateURL) {
                validHomepage = candidateURL
            } else {
                validHomepage = nil
            }

            // Enforce kind-specific payload integrity BEFORE consuming a unique ID slot
            switch kind {
            case .theme:
                guard validAccentHex != nil else { continue }
            case .skill:
                guard validSkillMarkdown != nil, !slugifySkillID(rawID).isEmpty else { continue }
            case .template:
                guard !validFiles.isEmpty else { continue }
            }

            // Disambiguate duplicate IDs deterministically
            var uniqueID = rawID
            if !usedIDsLower.insert(uniqueID.lowercased()).inserted {
                var suffix = 2
                while true {
                    let candidate = "\(rawID)-\(suffix)"
                    if usedIDsLower.insert(candidate.lowercased()).inserted {
                        uniqueID = candidate
                        break
                    }
                    suffix += 1
                }
            }

            let item = MarketplaceCatalogItem(
                id: uniqueID,
                kind: kind,
                name: rawName,
                author: author,
                version: version,
                summary: rawSummary,
                tags: tags,
                accentHex: validAccentHex,
                skillMarkdown: validSkillMarkdown,
                templateFiles: validFiles,
                homepageURL: validHomepage
            )
            if kind == .skill, safeSkillRelativePath(for: item) == nil {
                continue
            }
            parsed.append(item)
        }

        return parsed
    }

    public static func filterCatalog(
        _ items: [MarketplaceCatalogItem],
        kind: MarketplaceItemKind?,
        query: String
    ) -> [MarketplaceCatalogItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return items.filter { item in
            if let kind, item.kind != kind {
                return false
            }
            if trimmed.isEmpty {
                return true
            }
            if item.name.lowercased().contains(trimmed)
                || item.summary.lowercased().contains(trimmed)
                || item.author.lowercased().contains(trimmed)
                || item.id.lowercased().contains(trimmed) {
                return true
            }
            return item.tags.contains { $0.lowercased().contains(trimmed) }
        }
    }

    public static func safeSkillRelativePath(for item: MarketplaceCatalogItem) -> String? {
        guard item.kind == .skill else { return nil }
        let slug = slugifySkillID(item.id)
        guard !slug.isEmpty else { return nil }
        let path = ".3012/skills/\(slug).md"
        guard AgentFilePatchEngine.isSafeRelativePath(path),
              !AgentContextSecretGuard.isSensitivePath(path) else {
            return nil
        }
        return path
    }

    public static func safeTemplateInstallFiles(
        for item: MarketplaceCatalogItem,
        folderName: String
    ) -> [(relativePath: String, content: String)]? {
        guard item.kind == .template,
              !item.templateFiles.isEmpty,
              item.templateFiles.count <= maxFilesPerTemplate else {
            return nil
        }
        let cleanFolder = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidTemplateFolderName(cleanFolder) else {
            return nil
        }

        var result: [(relativePath: String, content: String)] = []
        var seenTargetsLower: Set<String> = []

        for file in item.templateFiles {
            guard isAllowedInstallRelativePath(file.relativePath),
                  file.content.utf8.count <= maxTemplateFileBytes,
                  !file.content.contains("\0") else {
                return nil
            }
            let cleanedRel = file.relativePath.hasPrefix("./")
                ? String(file.relativePath.dropFirst(2))
                : file.relativePath
            let targetPath = "\(cleanFolder)/\(cleanedRel)"
            guard isAllowedInstallRelativePath(targetPath) else {
                return nil
            }
            guard seenTargetsLower.insert(targetPath.lowercased()).inserted else {
                return nil
            }
            result.append((relativePath: targetPath, content: file.content))
        }

        guard !result.isEmpty,
              !hasFileVsDirectoryCollision(normalizedPaths: result.map(\.relativePath)) else {
            return nil
        }
        return result
    }

    private static func hasFileVsDirectoryCollision(normalizedPaths: [String]) -> Bool {
        var filePathsLower: Set<String> = []
        var ancestorDirPrefixesLower: Set<String> = []
        for path in normalizedPaths {
            let lower = path.lowercased()
            filePathsLower.insert(lower)
            let parts = lower.split(separator: "/", omittingEmptySubsequences: true)
            if parts.count > 1 {
                var prefix = ""
                for idx in 0..<(parts.count - 1) {
                    prefix = prefix.isEmpty ? String(parts[idx]) : "\(prefix)/\(parts[idx])"
                    ancestorDirPrefixesLower.insert(prefix)
                }
            }
        }
        for filePath in filePathsLower where ancestorDirPrefixesLower.contains(filePath) {
            return true
        }
        return false
    }

    private static func slugifySkillID(_ raw: String) -> String {
        var out = ""
        var prevDash = false
        for scalar in raw.lowercased().unicodeScalars {
            let v = scalar.value
            if (v >= 97 && v <= 122) || (v >= 48 && v <= 57) {
                out.unicodeScalars.append(scalar)
                prevDash = false
            } else if v == 45 || v == 95 || v == 46 || v == 32 {
                if !out.isEmpty && !prevDash {
                    out.append("-")
                    prevDash = true
                }
            }
            if out.count >= 64 { break }
        }
        while out.hasSuffix("-") {
            out.removeLast()
        }
        return out
    }
}

// MARK: - #42 Project Showcase Card & Changelog Generator
