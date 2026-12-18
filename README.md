<div align="center">
  <p>
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/userlethekhoi/3012/4ddf2a9a9df5c3b1442282c5fcf15b13a8e94599/Resources/Brand/3012-banner.svg" />
      <img src="https://raw.githubusercontent.com/userlethekhoi/3012/4ddf2a9a9df5c3b1442282c5fcf15b13a8e94599/Resources/Brand/3012-banner-light.svg" width="680" alt="3012 — Native Code Editor &amp; Remote Workstation for iOS" />
    </picture>
  </p>
  <p><strong>Native Code Editor, Remote Development Workstation &amp; Agentic IDE for iOS and iPadOS</strong></p>

  <p>
    <strong>Tiếng Việt</strong> |
    <a href="README.en.md">English</a> |
    <a href="README.zh-CN.md">简体中文</a> |
    <a href="README.ja.md">日本語</a> |
    <a href="README.ko.md">한국어</a> |
    <a href="README.ru.md">Русский</a> |
    <a href="README.es.md">Español</a>
  </p>

  <p>
    <a href="https://github.com/userlethekhoi/3012/actions/workflows/build-ipa.yml">
      <img src="https://img.shields.io/github/actions/workflow/status/userlethekhoi/3012/build-ipa.yml?branch=main&style=flat-square&label=CI%20Build" alt="CI Build Status" />
    </a>
    <a href="https://github.com/userlethekhoi/3012/releases/latest">
      <img src="https://img.shields.io/github/v/release/userlethekhoi/3012?style=flat-square&label=Latest%20Release&color=2563eb" alt="Latest Release" />
    </a>
    <a href="https://github.com/userlethekhoi/3012/releases/latest/download/3012-Unsigned.ipa">
      <img src="https://img.shields.io/badge/Download-3012--Unsigned.ipa-10b981?style=flat-square" alt="Download Unsigned IPA" />
    </a>
    <img src="https://img.shields.io/badge/Version-v9.15.0-2563eb?style=flat-square" alt="Version v9.15.0" />
    <img src="https://img.shields.io/badge/Platform-iOS%2015.0%2B%20%7C%20iPadOS%2015.0%2B-1e293b?style=flat-square" alt="Platform" />
    <img src="https://img.shields.io/badge/Swift-5.10-f05138?style=flat-square" alt="Swift 5.10" />
    <a href="LICENSE">
      <img src="https://img.shields.io/badge/License-GNU%20AGPLv3-0f766e?style=flat-square" alt="GNU AGPLv3 License" />
    </a>
  </p>
</div>

---

## Tổng quan

**3012 v9.15.0** (Build `57`, `com.dev.app3012`) là môi trường phát triển tích hợp (IDE) thuần Native mã nguồn mở (**Open-Core GNU AGPLv3**) dành cho **iOS 15.0+** và **iPadOS 15.0+**, được thiết kế để mang quy trình làm việc chuẩn **VS Code** & **Cursor** lên thiết bị di động mà không đánh đổi hiệu năng qua lớp bọc WebView/Electron.

### Điểm mới nổi bật trên v9.15.0 (Build 57) — 3012 Cloud Remote AI Catalog & In-App Update Notifications
- **Đồng bộ Danh mục AI Free Từ Xa (`CloudBootstrapCore` + `AIAgentService`):** Tự động đồng bộ danh mục AI Free, thêm/bớt model theo thời gian thực từ `3012 Cloud` (`GET /v1/bootstrap` kèm ETag `304 Not Modified` tiết kiệm băng thông, xác thực IP công khai fail-closed, và tự động dự phòng mượt sang `nejib1/Free-LLM` cùng danh sách ngoại tuyến khi không có mạng).
- **Thông Báo Cập Nhật Ứng Dụng Trong App (Soft & Force Update):** Hiển thị banner cập nhật gọn nhẹ khi có phiên bản/build mới kèm ghi chú thay đổi tiếng Việt/Anh, hỗ trợ nút bỏ qua phiên bản hiện tại (với cập nhật tùy chọn), chế độ yêu cầu cập nhật tối thiểu (`min_supported_build`) khi cần vá lỗi nghiêm trọng, và mục **Kiểm tra cập nhật & Máy chủ 3012 Cloud** ngay trong `Cài đặt`.

### Điểm nổi bật từ v9.14.0 (Build 56) — iOS 26/27 Liquid Glass Keyboard & Composer Layout Fix
- **Khắc phục triệt để lỗi đè khung nhập AI Chat trên iOS 26/27 (Liquid Glass):** Gỡ bỏ thanh `ToolbarItemGroup(placement: .keyboard)` động gây nổi viên nang kính đè lên khung chat và tạo khoảng trống thừa trên bàn phím (`AIChatComposerView`, `LeftExplorerDrawer`), thay bằng nút hạ bàn phím tích hợp gọn ngay trong hàng nút của khung nhập khi đang gõ kết hợp chạm khoảng trống (`UITextInput`) và vuốt xuống tương tác.
- **Tránh bàn phím native không trễ/lệch khung:** Loại bỏ 2 lớp `GeometryReader` và khung chiều cao cứng bọc quanh `AIAgentSidePanel` (`App3012Main`, `AIAgentSidePanel`), đồng thời hoàn thiện vùng an toàn đáy cho chế độ AI chia đôi màn hình trên iPad.

### Điểm nổi bật từ v9.13.0 — Pass 8 Deep Hardening, Darwin JSON Type Safety & BuildQueue Cleanup
- **Bảo vệ Kiểu JSON `NSNumber`/`CFBoolean` trên Darwin & Linux:** Đồng bộ kiểm tra kiểu chặt giữa số nguyên/số thực và boolean JSON xuyên suốt `AgentToolkitV3Core` (danh sách tác vụ Todo), `LocalAIAuthCore` (JWT `exp` & `LocalChatGPTAccountsCheckParser`), `GitProCore` (GitHub Gist) và `GitHubPRCore` (Pull Requests / Issues / Files), ngăn ép kiểu nhầm giữa `0`/`1` và `false`/`true` khi cầu nối `NSNumber` trên Darwin.
- **Khắc phục Rò rỉ Khóa Workspace trong `BuildQueue.done()` (BuildServer):** Loại bỏ kiểm tra `still_queued` dư thừa để `active_ws_keys` chỉ theo dõi chính xác các tác vụ CAS đang chạy, tránh giữ khóa workspace vĩnh viễn khi tác vụ chờ bị hủy (`cancel`) hoặc bị thay thế bởi lần gửi mới (`submit`).
- **Mở rộng Kiểm thử Hồi quy Pass 8:** Bổ sung `testV913Pass8HardeningRegressions()` trong `Tests/CoreRegressionTests.swift` kiểm tra parity Darwin/Linux cho các bộ phân tích JSON lõi cùng bài kiểm thử vòng đời `active_ws_keys` trong `BuildServer/tests/test_build_server.py`.

### Điểm nổi bật từ v9.12.0 — Pass 7 Deep Hardening, Process Lifecycle & Parser Safety
- **An toàn Core Parser, `NSNumber`/`Bool` trên Darwin & Giới hạn SQLite:** Khắc phục lỗi cắt chuỗi `\r\n` trên `OnDeviceAgentToolParser`, chống tràn `Int(Double)` trên `VPSOpsParser` (kẹp tỷ lệ dung lượng ổ đĩa tối đa `100%`) và `GitGraphCore` với mốc ngày cực trị, sửa nhận diện `NSNumber`/`Bool` cho `execution_count` (`JupyterNotebookCore`) và `model_count` (`FreeLLMDirectoryCore`), đồng thời bổ sung giới hạn câu lệnh trong `SQLiteRunnerCore` chống treo hoặc tăng bộ nhớ không giới hạn.
- **Dọn dẹp Tiến trình Con/Cháu Đa Nền tảng (`run_supervisor.py` & PC Sync Companion):** Tải lười `ctypes` trong nhánh Linux và theo dõi nhóm tiến trình (`pgid_gone` / `pgid_alive`) trong `run_supervisor.py` để bảo đảm tiến trình con chống `SIGTERM` hoặc chạy nền trên macOS/BSD & Linux đều được kết thúc trước khi xác nhận hoàn tất; đồng bộ kiểm tra `process.kill(-pid, 0)` cho `exec_cmd` trên `PCSyncCompanionScript`.
- **Khóa Workspace Nguyên tử & Bảo vệ `fs.watch` trên BuildServer:** Bổ sung `BuildQueue.try_acquire_workspace_lock()` khóa nguyên tử dưới `self.cond` loại bỏ tranh chấp TOCTOU giữa `prune_storage()` và `prune_workspace_locks()`, đồng thời gắn bộ lắng nghe `watcher.on("error", ...)` cho `fs.watch` trong mẫu `/sync.mjs`.
- **Mở rộng Kiểm thử Hồi quy Đa Nền tảng:** Bổ sung `testV912Pass7HardeningRegressions()` trong `Tests/CoreRegressionTests.swift`, kiểm thử dọn dẹp nhóm tiến trình đa nền tảng (macOS + Linux) trong `Tests/test_run_supervisor.py` và kiểm thử khóa workspace nguyên tử / `fs.watch` trong `BuildServer/tests/test_build_server.py`.

### Điểm nổi bật từ v9.11.0 — Pass 6 Deep Hardening, BuildServer & Runtime Resilience
- **PC Sync Companion (`/sync.mjs`) & VS Code Extension:** Xử lý trọn vẹn gói `hello` lần hai sau khi nâng cấp LAN, chuẩn hóa đường dẫn Relay gốc (`https://build.kaydus.xyz` → `/v1/sync`), và chạy `exec_cmd` trong nhóm tiến trình tách biệt (`detached: true` / `taskkill /t /f`) kèm trả về mã thoát `124` ngay khi quá hạn 30 giây tránh rò rỉ tiến trình cháu.
- **Gia cố BuildServer & Sandbox Container Theos:** Đóng FD 3 (`3>&-`) cho lệnh `unzip` và `make` trong `entrypoint.sh` chống giả mạo khung tar vào luồng artifact, giới hạn tối đa `64` tệp artifact duy nhất trong `extract_artifacts_stream()`, tự sửa quyền thư mục `chmod 000` sau khi container kết thúc và trước khi dọn `prune_storage()`, cùng xử lý an toàn `EMPTY_SHA256` trong manifest CAS.
- **VPS Agent Worker, Codex Bridge & QuickJS CommonJS:** Áp dụng `O_NOFOLLOW | O_NONBLOCK` + `fstat` trên `agent_worker.py`, tránh ngắt sớm tác vụ vừa `queued` nhờ đánh dấu PID trong `worker.lock`, đồng bộ khóa đọc `challenge`/`login_error` và bảo vệ trạng thái job trên `codex_bridge.py`, đồng thời loại bỏ ký tự tách dòng Unicode (`\u2028`/`\u2029`) khỏi `sourceURL` trên `commonjs_loader.js`.
- **An toàn Core Parser, Đường dẫn Nhạy cảm & Kiểm thử Hồi quy:** Chống tràn số nguyên/lỗi chuyển đổi `Int(Double)` trên `TestExplorerCore` và `StructuredLogParserCore`, đồng bộ chặn `.3012baseline.json`/`.3012deleted.json`/`.3012git.json` trên `CommonJSModuleResolver` & `ProjectFileAccess`, cùng bộ kiểm thử hồi quy mở rộng cho Swift Core, PC Sync và BuildServer.

### Điểm nổi bật từ v9.10.0 — Pass 5 Deep Security, SSRF Parity & Reliability Hardening
- **PC Sync 4G/5G Quick PIN Relay & Khóa VS Code `k3012_`:** Nâng cấp chuyển phòng mượt mà từ **Quick PIN** sang khóa cố định trên Relay 4G/5G kèm hỗ trợ chính thức định dạng khóa `k3012_` của tiện ích **VS Code Sync**, đồng thời chặn tiêm ký tự xuống dòng/Unicode separator trong script đồng bộ cục bộ (`PCSyncCompanionScript`).
- **Privacy Blur đa cửa sổ iPadOS, Face ID & Điều phối Sheet (`ActiveRootSheet`):** Nâng cấp **Privacy Blur Window Shield** theo từng `UIWindowScene` trên iPadOS kèm khắc phục điều kiện tranh chấp khi mở khóa **Face ID**; làm mới bộ định tuyến `ActiveRootSheet` tránh kẹt modal và mở rộng `LiveServerWebView` hỗ trợ an toàn khung nội dung `srcdoc`/`blob:`.
- **Bảo vệ Tập tin FIFO/Symlink (`O_NONBLOCK | O_NOFOLLOW`), `.3012/` & Trình sửa `.env`:** Áp dụng mở tệp với cờ `O_NONBLOCK | O_NOFOLLOW` chống treo FIFO và đánh tráo symlink, khóa chặt đường dẫn `.3012/` lồng nhau hoặc tên tệp kỹ năng không hợp lệ, và đảm bảo bảo toàn chuỗi khóa PEM chứa `\n` khi đọc/lưu khứ hồi trên **Visual `.env` Editor**.
- **Đồng nhất Chống SSRF (Fail-Closed DNS/Peer-IP), SSE `[DONE]` & An toàn Vòng đời Theos/SSH:** Mở rộng hàng rào chống SSRF fail-closed kiểm tra cả DNS lẫn IP kết nối thực tế xuyên suốt `AIProvider` (kèm xử lý chuẩn `[DONE]` SSE), `Ecosystem`, `SecurityVault`, `PowerTools`, `DevOps`, `MCP`, `CodeRunner` và `OnDeviceAgent`; tăng độ an toàn khi hủy tiến trình **Theos Build** và giải phóng tài nguyên dứt điểm trong `deinit` của kết nối **SSH**.

### Điểm nổi bật từ v9.9.0 — Pass 4 Deep Security & Stability Hardening
- **Gia cố E2EE PC Sync Relay & Companion (`sync.mjs` / `sync_review.js` / VS Code Extension):** Bổ sung chuẩn hóa đường dẫn không phân biệt chữ hoa trên Windows (`normalizeFsPath`) cho cổng kiểm tra buffer chưa lưu (`syncHasDirtyDocuments`), siết giới hạn khung WebSocket, khóa chống dò mã PIN theo IP và bảo vệ đồng bộ nguyên tử hai chiều không cho phép ghi qua symlink hoặc phân đoạn nhạy cảm (`.git`, `.3012`, `.3012meta`, `.3012vault`).
- **Privacy Blur Window Shield phủ trên mọi Modal & Sandbox `LiveServerWebView`:** Nâng lớp phủ **Privacy Blur** lên cấp cửa sổ `UIWindow` phủ kín cả sheet/modal khi chuyển ứng dụng; cách ly chặt hơn khung **Live Server Preview** (`LiveServerWebView`) và bảo vệ **khóa riêng Ed25519** trong **iOS Keychain**.
- **Ổn định Trình soạn thảo, Điều phối Sheet & Âm thanh nền:** Đồng bộ chính xác trạng thái văn bản/con trỏ trên `RunestoneEditorView` và sửa lỗi chuyển tiếp `ActiveRootSheet`; tối ưu an toàn định tuyến âm thanh giữa `VoiceDictationService` và `AudioKeepAliveCoordinator` khi thu âm giọng nói song song chạy ngầm.
- **Giới hạn `SQLiteRunnerCore` 1 MiB, Gia cố Mach-O, `install.sh` & Core Guards:** Áp đặt ngưỡng `SQLITE_LIMIT_LENGTH = 1 MiB` tránh tràn RAM khi truy vấn `zeroblob`, định dạng an toàn `SQLITE_BLOB` (`<BLOB nB>`) và `formatTable`, chặn tràn số nguyên/trôi mốc trên `FreeLLMDirectoryCore`, `AgentToolkitV3Core`, `AIQuotaAndUsageCore`, `DevOpsAndNetCore` (`VPSSSLCertStatus`), tăng cường kiểm tra header **Mach-O** và gia cố kịch bản triển khai `BuildServer/install.sh`.

### Điểm nổi bật từ v9.8.0 — Pass 3 Deep Security, Isolation, Runtime & UI Hardening
- **Cách ly AI, Chống SSRF & Đồng bộ an toàn:** Rà soát và trung lập hóa cấu hình cổng AI mặc định (`Custom AI Gateway`), bảo vệ nghiêm ngặt đường dẫn `.git`/`.3012`/`.3012meta` không phân biệt chữ hoa/dấu chấm/khoảng trắng trên cả `sync_review.js` và `sync.mjs`, kiểm duyệt host `github.com`/`www.github.com` chống giả mạo và xác thực chặt scheme `http`/`https` trước khi mở `SFSafariViewController`.
- **Gia cố ZIP, Mach-O, Markdown XSS & Bí mật qua `stdin`:** Truyền mật khẩu Multi-DB qua `stdin` (`IFS= read -r _3012_DB_PWD`) thay vì nhúng lên dòng lệnh SSH, gia cố kiểm tra cấu trúc ZIP/Mach-O và chống XSS khi hiển thị Markdown, đồng thời bổ sung giới hạn kích thước 5 MB + tự dọn tệp tạm Inbox cho trình nhập Theme `.json` và `.ipa`/`.dylib`.
- **Hoàn thiện Core Logic (`WebhookInspector`, `DAP`, `Vim`, `SkillHub`, `PairRoom`):** Chặn tràn số nguyên `Content-Length` và chuẩn hóa phương thức HTTP lạ, so sánh token hằng thời gian an toàn độ dài, mở rộng kiểm tra ngoặc cân bằng có giới hạn độ sâu cho điều kiện breakpoint DAP, bảo toàn kết thúc dòng `CRLF` khi di chuyển Vim và giữ nguyên nội dung Skill khi `---` không đóng.
- **Hợp nhất Sheet/Alert & Tối ưu Giao diện SwiftUI:** Gộp `.alert` / `.sheet` xếp chồng thành route enum đơn trên `ProjectAgentToolsSheet` và `GitHubAccountAndReposSheet` (kèm generation token chống ghi đè dữ liệu cũ), khắc phục đua trạng thái đóng sheet lồng nhau trên `TheosBuilderSheet`, thay `Timer.publish` bằng vòng lặp `.task` có thể hủy và bảo toàn `preventScreenSleep` trên `ServerKioskModeSheet`, đồng thời cache ảnh QR và thông tin dự án `xtool` khỏi `body`.

### Điểm nổi bật từ v9.7.0 — Pass 2 Full-Codebase Security, Stability, BuildServer & UI Hardening
- **Siết chặt Symlink nội bộ, OAuth & Chống SSRF (RFC 6890):** Chặn cả symlink nội bộ lẫn symlink đứt gãy trên `ProjectFileAccess`, `SnapshotTarArchive`, `TextFileTransaction`, lưu trữ dự án, giải nén `.vsix`/`.zip` và **PC Sync**; chặn tấn công duyệt đường dẫn (`..`, `%2e`, `\`) ở URL xác thực OAuth Device Flow (`LocalAIAuthCore`) và loại bỏ địa chỉ IPv4 dành riêng theo **RFC 6890**, `.home.arpa`, cổng `:0` cùng ký tự `\` trên bộ kiểm duyệt HTTPS công khai.
- **Bảo vệ Truy vấn DB, Điều kiện Breakpoint DAP & Công cụ MCP Mức 3:** Mở rộng nhận diện truy vấn ghi/nguy hiểm trong `MultiDBQueryCore` (`INTO OUTFILE`, `INTO DUMPFILE`, lệnh client `\!` kể cả sau chú thích hoặc nhiều câu lệnh), thay bộ lọc điều kiện breakpoint DAP bằng trình kiểm tra biểu thức đóng chặt (`DAPProtocolCore`), và yêu cầu xác nhận rõ ràng ở **Level 3 Auto** đối với công cụ **Remote MCP** có tính phá hủy hoặc chưa xác minh chỉ đọc.
- **Ổn định Hạn mức AI (`AIQuotaAndUsageCore`), Next-Edit & Live Pair Coding:** Khắc phục tràn/số phi hữu hạn (`inf`/`nan`/`1e25`) khi phân tích header rate-limit và bộ đếm lùi reset, giữ nguyên snapshot hạn mức tuần **7 ngày** qua ngưỡng dọn 24 giờ, phản ánh chính xác trạng thái chạm trần **HTTP 429 (`Retry-After` / `remaining == 0`)**, sửa mẫu gọi hàm Python (`param=None`) trong **Next-Edit Predictor** và bảo toàn ký tự đang gõ song song trên trình duyệt **LAN Live Pair**.
- **Gia cố BuildServer & Độ ổn định Dịch vụ / Giao diện:** Bổ sung khóa ghim blob CAS chống tranh chấp dọn dẹp, kiểm tra trước giới hạn tần suất và đặt chỗ kết nối WebSocket Relay trên **BuildServer** kèm tự dọn tệp tạm qua `trap` trong `entrypoint.sh`; đồng bộ trạng thái **Biometric Vault**, **Performance Watchdog**, lưu tệp `.env` an toàn có kiểm tra `lstat`, trình chọn tệp hệ thống (`NativeDocumentPickerPresenter`) và phần mở rộng **VS Code Sync**.

### Điểm nổi bật từ v9.6.0
- **Gia cố Sandbox & Chống thoát Symlink toàn diện:** Chặn `SQLite ATTACH` (`SQLITE_LIMIT_ATTACHED = 0` + authorizer chặn `PRAGMA writable_schema`), áp dụng `SecretGuard` và kiểm tra symlink cho `QuickJS require()`, đồng thời siết chặt bảo vệ symlink cho **Live Server**, **Git**, **Skill Hub** và tệp **`.env`**.
- **Bảo mật BuildServer (`/sync.mjs`) & WebSocket RFC 6455:** Khắc phục nguy cơ chèn mã JavaScript trên endpoint `/sync.mjs` của BuildServer và chuẩn hóa khung **RFC 6455 Pong** giúp giữ kết nối WebSocket ổn định.
- **Ổn định AI Agent, Auto-Compaction & Dữ liệu phiên:** Bảo toàn nội dung đang streaming khi chạy **Auto-Compaction**, che `[redacted]` cho truy vấn web thuần bí mật, cách ly vòng lặp biến `.http` khỏi `secretResolver`, chống phục hồi bộ nhớ đã xóa trong khối quản lý `.3012rules` và tự cô lập checkpoint JSON hỏng không làm gián đoạn khởi chạy.
- **Bảo vệ tệp lớn (>2 MiB) & An toàn Watchdog `beginBackgroundTask`:** Bổ sung ngưỡng bảo vệ trên `WorkspaceManager` cho tệp lớn hơn **2 MiB** tránh tràn RAM (OOM) và đồng bộ hóa an toàn `beginBackgroundTask` trước bộ giám sát nền của iOS.
- **Mượt hóa điều hướng, `ColorPicker` & Khử rò rỉ tài nguyên:** Hoàn thiện bàn giao điều hướng giữa `ConnectionsHub` / `ServerKiosk`, cố định danh tính `InlineColorLiteral` sửa lỗi giật/mất hàng khi kéo `ColorPicker`, và loại bỏ rò rỉ tài nguyên trên **Voice**, **Audio** và **PC Sync**.

### Điểm nổi bật từ v9.5.0
- **Tìm kiếm Web thời gian thực & Thẻ trích dẫn (`web_search` + Citations):** Cho phép AI Coding Agent tra cứu tài liệu web công khai theo thời gian thực với hàng rào chặn bí mật (`SecretGuard`) và chống SSRF nghiêm ngặt, hiển thị thẻ trích dẫn nguồn có thể chạm mở trực tiếp.
- **Vision Image Annotator:** Khoanh vùng, vẽ mũi tên và ghi chú trực tiếp lên ảnh chụp màn hình hoặc ảnh chụp Live Preview trước khi gửi cho Vision AI phân tích lỗi giao diện.
- **Code Canvas & Smart Apply:** Mở khối mã nguồn từ phản hồi AI dưới dạng bảng Canvas toàn khung và áp dụng thông minh (Smart Apply) vào tệp đang mở kèm kiểm tra an toàn.
- **Bộ nhớ AI tùy chỉnh & Đồng bộ `.3012rules` (Editable AI Memory):** Quản lý các quy tắc ghi nhớ cấp Toàn cục & Dự án (tự động từ chối dữ liệu bí mật) và đồng bộ hai chiều an toàn vào khối quản lý của `.3012rules` mà vẫn giữ nguyên quy tắc người dùng tự viết.
- **Autonomous Fix Loop & Quota-Aware Smart Fallback:** Hỗ trợ vòng lặp tự kiểm tra và sửa lỗi có kiểm soát, cùng gợi ý chuyển hồ sơ AI thông minh khi hạn mức đạt ≥95% hoặc gặp HTTP 429 (ưu tiên giữ ranh giới Workspace Business/Personal).
- **Tìm kiếm sâu lịch sử Chat, Xuất `.md` & TTS Read Aloud:** Tìm kiếm toàn văn tiếng Việt không phân biệt dấu (`đ`/`Đ`) kèm trích đoạn, xuất phiên hội thoại sang Markdown (`.md`) đầy đủ khối code + nguồn trích dẫn và đọc to phản hồi trên thiết bị.
- **Trải nghiệm Di động iOS 15–27 (`Tap-to-Dismiss Keyboard` & 1-Tap Git Push Connect):** Chạm vùng trống để ẩn bàn phím mượt mà không cản nút bấm trong AI Chat, Explorer (Git/Search/SSH) và Settings; bấm `Push` tự động mở ngay luồng kết nối tài khoản GitHub hoặc Publish repository mới chỉ với 1 chạm, kèm tách nhánh quan sát `OnDeviceAgent` giúp Editor không phải vẽ lại toàn cục khi Agent chạy ngầm.

### Điểm nổi bật từ v9.0.0
- **Studio AI Mobile UI:** Thiết kế lại trải nghiệm AI Chat di động tối giản, sắc nét theo phong cách Studio với **Live Process Capsule** gọn gàng, danh sách kiểm tra tác vụ (`Agent Checklist`) trực tiếp và kiểm soát hoàn toàn bố cục từ màn hình nhỏ iPhone đến iPad.
- **Background AI Agent, Thông báo iOS & Floating Agent Pill:** Cho phép AI Coding Agent tiếp tục chạy ngầm an toàn khi rời ứng dụng hoặc thu gọn bảng chat, gửi thông báo cục bộ iOS khi hoàn tất/cần duyệt thao tác (chạm mở thẳng AI Chat), kèm **Floating Background Agent Pill** nổi tinh gọn trên Editor với nút `[Mở]` và dừng nhanh `[■]`.
- **35+ Agent Tools & Dynamic Tool Pruning:** Nâng cấp bộ công cụ Agent cục bộ lên hơn **35 công cụ chuyên sâu** (`grep_regex`, `get_file_outline` đa ngôn ngữ Swift/TS/Python/Logos, `apply_unified_diff` nguyên tử, `batch_replace_in_project`, `inspect_live_preview` F12, `inspect_build_errors`, `run_http_request` kèm hàng rào chống SSRF chặt chẽ, `resolve_merge_conflict`, `update_agent_todo`...) cùng cơ chế **Dynamic Tool Pruning** chỉ gửi schema công cụ phù hợp ngữ cảnh.
- **Bộ theo dõi Token & Hạn mức Giờ / Phiên / Tuần (`AIQuotaAndUsageCore`):** Theo dõi token vào/ra/cached và hạn mức cuộn `1h` / `5h` / `24h` / `7d` tách biệt cho từng hồ sơ AI và Workspace ChatGPT Personal/Business, kết hợp đọc trực tiếp header rate-limit từ server (Codex/ChatGPT, OpenAI, Anthropic, OpenRouter).
- **Tăng tốc kết nối TLS Pre-Warm & Tùy chọn Reasoning Effort:** Khởi động trước phiên TLS và chỉ mục ngữ nghĩa BM25 nền để gửi prompt tức thì, đồng thời cho phép chọn nhanh mức suy luận **`Fast` / `Balanced` / `Deep`** phù hợp từng tác vụ.
- **Khắc phục triệt để `Outbox chờ duyệt` & Privacy Blur:** Chỉ hiển thị thanh `Outbox chờ duyệt` khi có PC ghép đôi thực sự, bổ sung nút `Xoá` / `✕` 1 chạm dọn sạch Outbox ngay lập tức, đồng thời đảm bảo lớp phủ Privacy Blur hoạt động ổn định và nhất quán.

### Điểm nổi bật từ v8.5.0
- **Thiết kế lại AI Chat Toàn Màn Hình cho Di động (Zero Forced Persona):** Hiển thị AI Chat **100% tràn viền (edge-to-edge)** trên iPhone và hỗ trợ chuyển đổi linh hoạt Split / Toàn màn hình trên iPad; gỡ bỏ hoàn toàn nhân cách ép buộc để phản hồi kỹ thuật tự nhiên, trung lập và nhất quán theo ngữ cảnh người dùng.
- **Tối ưu Streaming 60–120fps & Bộ nhận diện 18 Logo AI Chuẩn Vector:** Tách trạng thái token streaming (`AIAgentStreamState`), gộp delta theo chu kỳ ~55ms (`AIStreamCoalescerCore`), kết hợp trình phân tích Markdown tuyến tính O(n) (`AIMarkdownBlockParser`) không gây giật khi cuộn; hoàn thiện lại toàn bộ **18 logo nhà cung cấp AI** sắc nét trên cả Light/Dark Mode.
- **Vision AI + Chụp nhanh Live Preview 1 Chạm & Inline Ghost Text (`Tab`):** Chụp ảnh trực tiếp từ khung Live Web Preview (`WKWebView`) gửi thẳng cho Vision AI để soát lỗi giao diện; tích hợp **Inline Ghost Text Autocomplete** (Fill-In-the-Middle) ngay tại con trỏ, nhận nhanh bằng phím `Tab` hoặc nút chèn trên Pro Coding Bar.
- **Trình Giải quyết Xung đột Git Merge 3-Way Trực quan:** Tự động phát hiện khối xung đột (`<<<<<<<` / `|||||||` diff3 / `=======` / `>>>>>>>`), hiển thị banner 1 chạm trên Editor và trong Git Pro Studio để chọn giữ bản Current / Incoming / Both / Custom an toàn kèm Checkpoint, hoặc chuyển nhanh sang AI hỗ trợ hòa trộn.
- **Remote MCP Client, Bộ sưu tập `.http` / GraphQL / WebSocket, Parallel Read Tools & Local Watchdog:** Hỗ trợ kết nối máy chủ **Remote MCP** chuẩn JSON-RPC 2.0 / SSE (kèm hàng rào chống SSRF và phân quyền `readOnlyHint`), thực thi & xuất mã (`curl` / `fetch` / `URLSession` ẩn bí mật) cho tệp **`.http` / GraphQL / `wss://`**, chạy song song các công cụ đọc của Agent để giảm độ trễ, và **Local Performance Watchdog** (100% cục bộ, không telemetry) ghi nhận treo luồng chính / thoát bất thường (OOM Jetsam).

### Nền tảng từ v8.0.0
- **Free AI Gateway (Dùng ngay không cần API Key) & Danh mục Free-LLM:** Tự động sẵn sàng ngay lần mở đầu tiên qua **Kilo AI Gateway** (`kilo-auto/free`, 0 API key) kèm nguồn dự phòng **AI Horde** và danh mục 90+ nhà cung cấp miễn phí cập nhật hằng ngày từ dự án mã nguồn mở `nejib1/Free-LLM` (chỉ chấp nhận HTTPS công khai & chuẩn OpenAI-compatible).
- **Unified AI Agent Chat v2 (`Ask` / `Plan` / `Agent`):** Hợp nhất Chat và On-Device Autonomous Agent với **22 Native Tools** (workspace, QuickJS, SQLite, SSH, Git, Theos, docs fetch), **Thinking / Reasoning Drawer**, bảng duyệt **Per-Hunk Diff** (Accept/Reject từng đoạn), **Time-Travel Restore & Fork**, **Auto-Compaction** quản lý ngữ cảnh dài, **Prompt Caching**, hàng đợi prompt và nút **1-Tap `Fix with AI`** trực tiếp từ Output, Web F12 (JS/Network) và Theos Build Log.
- **Unified Local AI Account Hub (Zero-VPS OAuth):** Đăng nhập trực tiếp trên thiết bị (`ASWebAuthenticationSession` + PKCE / Device Flow, lưu token trong Keychain) cho OpenAI / ChatGPT, Anthropic Claude, Google Gemini, OpenRouter và GitHub Copilot — hỗ trợ **tách biệt Workspace ChatGPT Personal / Business (SSO)** và tự động chuyển nhà cung cấp dự phòng.
- **SnapCode Zoom/Resize WYSIWYG Pro & Đại tu Giao diện/Icon Chuyên nghiệp:** Xem trước WYSIWYG thời gian thực hỗ trợ **Pinch-to-Zoom, kéo 2D & kéo chỉnh kích thước khung trực tiếp**, xuất ảnh mã nguồn Retina `@3x` PNG đúng tỷ lệ; tối ưu bố cục iPhone 375pt, độ tương phản Light/Dark Mode và bộ icon hệ thống gọn gàng tương thích tuyệt đối từ iOS 15.0+.
- **BuildServer `v2.0.3` Security Hardening & Editor Pro:** Gia cố cách ly sandbox và xác thực trên máy chủ build Theos `v2.0.3`, đồng bộ Agent đa cửa sổ iPadOS, hỗ trợ **Vim Quick Bar** (`ESC`, `0`, `$`, `dd`, `yy`, `p`, `:w`) trên Pro Coding Bar và **3-Finger Swipe** chuyển tab nhanh.

Vùng soạn thảo được xây dựng trực tiếp trên `UIKit` (`Runestone`) kết hợp **48 bộ phân tích cú pháp C/C++ `Tree-sitter` biên dịch tĩnh** (cuộn mượt 120Hz ProMotion) cùng **8 phân khu v7 Pro Studios** toàn diện — từ **AI Multi-Agent Swarm & BM25 Semantic Index**, **Sticky Scroll / Split Editor / Jupyter Notebook / Hex & Asset Studio**, **Visual Git Graph / Blame / LAN Live Pair / Gist**, **DAP Debugger / Multi-Framework Test Explorer / Log Tail / CP Stress Tester**, **Docker / VPS / Multi-DB / Cloud Deploy / Net-Crypto Belt**, **Biometric Face ID Vault / Secret Scanner / OSV.dev CVE Auditor / Safe Settings Sync**, **Code Walkthrough / Pomodoro / 30s Tour / iPadOS Multi-Window + Drag & Drop**, cho tới **Self-Hostable AI Gateway & Cloud Linux Sandbox Connectors, Community Marketplace và Project Showcase Card**.

> **Minh bạch Kiến trúc (Zero Embedded Secrets):** 3012 tách biệt rõ 3 lớp thực thi:
> 1. **100% Offline trên thiết bị:** Tree-sitter AST, QuickJS C VM, SQLite3, BM25 Semantic Index, Hex/SVG/Jupyter Parser, Secret Scanner, Net/Crypto Belt, Biometric Vault & Privacy Blur.
> 2. **Qua SSH VPS của chính bạn (`Citadel`):** Docker & Compose, Systemd/PM2 Ops, Multi-DB (`psql`/`mysql`/`redis-cli`/`mongosh`), Git Graph/Blame/Stash, DAP Debugger, Test Runner & CP Stress Tester.
> 3. **Connector HTTPS tự host / BYO Token:** AI Providers & AI Gateway, Cloud Linux Sandbox Broker, Cloud Deploy (Vercel/Cloudflare/Railway/Render/Fly.io), OSV.dev CVE Audit và GitHub REST API — không cài cắm khóa nhà phát triển hay máy chủ theo dõi ẩn.

---

## Tải xuống & Cài đặt

Mỗi bản cập nhật trên nhánh `main` được hệ thống GitHub Actions biên dịch tự động trên `macos-15` (Xcode 16+) và xuất bản dưới dạng gói **`3012-Unsigned.ipa`** tại mục **Releases** (đã kèm chữ ký ad-hoc tương thích trực tiếp với **TrollStore trên iOS 15/16+** và các công cụ ký chứng chỉ `.p12`).

- **Tải trực tiếp bản mới nhất:** [**3012-Unsigned.ipa (Latest Release)**](https://github.com/userlethekhoi/3012/releases/latest/download/3012-Unsigned.ipa)
- **Danh sách toàn bộ các bản phát hành & mã băm SHA-256:** [GitHub Releases](https://github.com/userlethekhoi/3012/releases)

### Hướng dẫn cài đặt (`.p12` / TrollStore / Sideload)

| Công cụ cài đặt | Yêu cầu | Quy trình thực hiện |
| :--- | :--- | :--- |
| **TrollStore** | iOS 15.0+ – 17.0 hỗ trợ CoreTrust | Mở trực tiếp `3012-Unsigned.ipa` bằng TrollStore để cài đặt vĩnh viễn, không cần gia hạn chứng chỉ. |
| **Feather / ESign / GBox** | Chứng chỉ `.p12` + `.mobileprovision` | Nhập chứng chỉ vào ứng dụng ký trên thiết bị, chọn `3012-Unsigned.ipa`, bấm **Sign & Install**. |
| **AltStore / SideStore** | Apple ID cá nhân (Miễn phí hoặc Trả phí) | Mở `3012-Unsigned.ipa` qua mục **My Apps (+)** để tự động ký và gia hạn định kỳ. |
| **Sideloadly (macOS / Windows)** | Apple ID hoặc chứng chỉ Developer | Kéo thả `3012-Unsigned.ipa` vào Sideloadly và cài đặt qua USB hoặc Wi-Fi. |

---

## Kiến trúc Hệ thống

```mermaid
flowchart TB
    subgraph UI["Presentation, Security & Multi-Window Layer (SwiftUI + UIKit 120Hz)"]
        Vault["Biometric Face ID Vault & App-Switcher Privacy Blur Shield"]
        Editor["Runestone 120Hz + Sticky Scroll + Pro Bar + Cmd+K + Split / Notebook / Hex"]
        Explorer["Activity Sidebar (Explorer • Search • Git • SSH/SFTP • Open VSX)"]
        Console["Resizable Bottom Panel (SwiftTerm • Output • Problems • Live Preview F12 Pro)"]
        Studios["v7 Pro Studios (AI Swarm • Git Pro • Debug/Test • DevOps • Security • Tour • Ecosystem)"]
    end

    subgraph Intelligence["Language, AI & Build Engine"]
        TS["48 Native Tree-sitter AST Parsers (64 Languages + VS Code Seti Icons)"]
        IntelliSense["Fuzzy / CamelCase / Member Trigger / Emmet / BM25 Semantic Index"]
        Formatter["CodeFormatterService + Project-Wide Regex Replace (Checkpoint-Safe)"]
        MobileBuild["Theos Builder (.deb/.dylib) & xtool Studio (SwiftPM .ipa + Mach-O .dylib Injector)"]
    end

    subgraph Runtime["Offline Native Runtimes, SSH VPS Ops & BYO HTTPS Connectors"]
        LiveSrv["Network.framework HTTP Server (:5500) + LAN Pair Coding + Webhook Inspector + Kiosk"]
        LocalJS["Interruptible QuickJS C VM + Native SQLite3 Runner + Offline Net/Crypto Belt"]
        SSH["Citadel NIOSSH + SFTP/chmod/ProxyJump + Docker/VPS/Multi-DB/DAP/Tests/Stress"]
        Connectors["BYO HTTPS Connectors (AI Gateway • Cloud Linux Broker • Cloud Deploy • OSV.dev)"]
    end

    Vault --> Editor
    Editor --> TS
    Editor --> IntelliSense
    Editor --> Formatter
    Explorer --> MobileBuild
    Console --> LiveSrv
    Console --> LocalJS
    Studios --> SSH
    Studios --> Connectors
```

---

## Tính năng Cốt lõi

### 1. Lõi Soạn thảo 120Hz, 64 Ngôn ngữ & Thanh Tab / Split View Chuẩn Desktop
- **48 bộ ngữ pháp `Tree-sitter` C/C++ biên dịch gốc** nhận diện 3 tầng (tên tệp cấu hình đặc biệt như `Dockerfile`, `Makefile`, `Package.swift`, `xtool.yml`, `Tweak.x`, hơn **145 phần mở rộng**, và kiểm tra `shebang` nội dung tệp), hiển thị **icon ngôn ngữ chuẩn VS Code Seti** trên cây thư mục và thanh tab.
- Hỗ trợ 64 ngôn ngữ từ Systems (`C`, `C++`, `Rust`, `Go`, `Zig`, `Objective-C`, `Logos`), Web (`HTML`, `CSS`, `SCSS`, `JS`, `TS`, `TSX`, `Vue`, `Svelte`, `Astro`), Mobile (`Swift`, `Dart`, `Kotlin`, `Java`), Scripting (`Python`, `PHP`, `Ruby`, `Lua`, `Elixir`) đến Config/Infra (`SQL`, `JSON`, `YAML`, `TOML`, `Makefile`, `CMake`, `Terraform`).
- **Hàng Tab VS Code riêng biệt:** Mở mới đặt bên trái, hỗ trợ ghim tab (`Pin Tab`), mở lại tab vừa đóng (`Cmd + Shift + T`), mở trực tiếp **tệp lẻ bên ngoài hoặc thư mục / file `.zip`** qua ứng dụng Files (tự giải nén dự án và đồng bộ 2 chiều qua `NSFileCoordinator`).
- **Khung Split View kéo giãn tự do:** Thanh chia có thể kéo điều chỉnh kích thước linh hoạt (nhấn đúp để đặt lại) cho bảng Console/Live Preview dưới đáy, khung Coding Agent bên phải và Markdown + Mermaid Split Preview.
- **Pro Coding Accessory Bar:** Bàn phím phụ 2 hàng tích hợp **Trackpad** di chuyển con trỏ/bôi đen kèm Haptics, phím mũi tên giữ để lặp, **Flick Keys** nhập nhanh cặp ngoặc/toán tử, phím **Tab** nhận Ghost Text, Undo/Redo/Copy/Paste 1 chạm và cử chỉ **Pinch-to-Zoom**.

### 2. Smart IntelliSense, Inline Ghost Text, Auto-Format & Báo lỗi Trực tiếp
- **VS Code-Grade IntelliSense (`CodeIntelligenceService`):**
  - Chấm điểm **Fuzzy Subsequence** và viết tắt **CamelCase / `snake_case`** (`gEBI` -> `getElementById`, `umap` -> `std::unordered_map`).
  - Kích hoạt gợi ý tức thì sau `.`, `->`, `::`, `#include <`, hỗ trợ viết code HTML/CSS/JS trong cùng tệp `.html`/`.vue`/`.svelte`, mở rộng **Emmet** (`!`, `div.card`, `ul>li*3`) và hiển thị **Ghost Completion mờ** ngay tại con trỏ (chạm chữ mờ hoặc bấm `Tab` để chèn).
  - Gợi ý từ khóa **Theos Logos** (`%hook`, `%orig`, `%ctor`, `MSHookFunction`), **`xtool.yml`** và **`Package.swift`**, kèm **Symbol Outline**, Breadcrumbs và **Find & Replace** nội tuyến (`Cmd + F`).
- **Tự động Format Code (`CodeFormatterService`):** Hỗ trợ **Format-on-Save / Format-on-Run** và `Cmd + Shift + F`, kết hợp trình định dạng công nghiệp trên VPS (`clang-format`, `gofmt`, `rustfmt`, `black`, `prettier`, `swift-format`...) với bộ format nội tuyến bảo toàn `\t` cho `Makefile` và `Go`.
- **Inline Diagnostics:** Tô màu trực tiếp dòng lỗi ngay trên Editor kèm tab **Problems** và nút chuyển sang Coding Agent.

### 3. Hệ thống Màu sắc Trạng thái File Chuẩn VS Code (`U` / `A` / `M` / `D`)
| Nhãn | Trạng thái | Màu hiển thị | Ý nghĩa |
| :---: | :--- | :--- | :--- |
| **`U`** | Untracked | Xanh lá (`#73C991`) | Tệp mới tạo trong workspace. |
| **`A`** | Added Code | Xanh lá (`#73C991`) | Tệp hiện có được bổ sung thêm dòng/khối code mới. |
| **`M`** | Modified | Vàng hổ phách (`#E2C08D`) | Tệp sửa đổi nội dung tại chỗ. |
| **`D`** | Deleted | Đỏ (`#F14C4C` + gạch ngang) | Tệp đã xóa — vẫn hiện tại vị trí gốc kèm nút **Khôi phục 1 chạm**. |

### 4. Built-in Live Server (`127.0.0.1:5500`), Web F12 Pro, Webhook Inspector & iPhone Server Kiosk
- **Live Server `:5500` & Web Inspector F12 Pro:** Máy chủ HTTP viết trực tiếp bằng `Network.framework` (hỗ trợ HTTP Range streaming, PIN bảo vệ LAN, Hot-Reload), đi kèm khung **Split Preview** tích hợp **Web F12 Pro** đầy đủ 3 tab: **Console + JS REPL** (1 chạm nhờ AI sửa lỗi JS), **Network (`fetch`/`XHR` waterfall + status + duration)** và **DOM & Storage (`localStorage`, cookies, cây DOM)**.
- **Webhook Inspector (`/__webhook/*`) & Chế độ iPhone Server Kiosk (`ServerKioskModeSheet`):**
  - Tận dụng iPhone phụ cắm sạc làm máy chủ LAN cục bộ với bảng theo dõi Pin / Nhiệt độ / RAM thực tế và màn hình tối **OLED Kiosk Shield**.
  - Bật bắt request tại `/__webhook/*` để kiểm thử webhook GitHub / Stripe / Telegram ngay trong mạng Wi-Fi nội bộ.
- **Chạy Offline 100% không cần JIT (`QuickJS` + `SQLite3` Native):**
  - Thực thi JavaScript bằng **QuickJS C VM** có cờ dừng nguyên tử và timeout thật (`LocalDaemonService` chạy Bot Telegram / tác vụ JS cục bộ trong phạm vi vòng đời iOS non-JB).
  - Thực thi truy vấn **`.sql` 100% offline** bằng `libsqlite3` tích hợp sẵn trên iOS kèm xuất bảng ASCII có giới hạn thời gian.

### 4.5. Unified AI Agent v2, Local AI Account Hub, Inline `⌘K`, SnapCode Pro, Arena & Skill Hub
- **Unified AI Agent Chat v2 (`OnDeviceAgentService` + `AgentEngineV2Core`):** Hoạt động thống nhất với 3 chế độ **`Ask` / `Plan` / `Agent`** và **22 Native Tools** (`list_files`, `read_file`, `search_code`, `patch_file`, `write_file`, `delete_file`, `run_local_js`, `run_sqlite`, `run_ssh_command`, `git_status`, `git_diff`, `theos_build`, `fetch_docs`...), tích hợp **Thinking Drawer**, **Per-Hunk Diff**, **Time-Travel Restore/Fork**, **Auto-Compaction**, **Prompt Caching**, **Ma trận Cấp quyền 4 mức** (`L0 Read-Only` → `L3 Full Auto + Guardrails`), **Project Checkpoint** và bảo vệ tệp bí mật (`AgentContextSecretGuard`).
- **Unified Local AI Account Hub & Tự động Dự phòng 429:** Hỗ trợ OAuth PKCE / Device Flow không cần VPS (kèm tách biệt Workspace **Personal / Business** cho ChatGPT), preset **GitHub Models (Free)**, **OpenRouter `:free`**, **Google Gemini Free Tier**, **Groq**, **Cerebras**, **Mistral**, **Apple On-Device** và **Ollama/LM Studio** kèm tự chuyển nhà cung cấp dự phòng khi gặp HTTP 429/503.
- **Công cụ Lập trình Di động Chuyên sâu:** **Inline AI Edit (`⌘K`)** với Diff preview giữ nguyên Undo, **SnapCode Zoom/Resize WYSIWYG Pro** chụp ảnh code Retina `@3x` PNG, **1-Tap `Fix with AI`** từ Output / Web F12 / Theos Build Log, **GitHub PR Diff Review / Approve / Merge & Issues**, **AI Model Arena** so sánh 2 model song song, và **Skill Hub** hỗ trợ thư viện mẫu lẫn `.3012/skills/*.md`.

### 5. Phát triển iOS Trên Máy: `xtool` Studio & Build Theos Tweak (`.deb` / `.dylib`)
- **xtool Studio (`XtoolBuildService`):**
  - Tạo nhanh dự án SwiftPM chuẩn `xtool.yml` (`SwiftUI App`, `SwiftUI App + Widget`, `Host App + .dylib`), đồng bộ hai chiều `Package.swift` ⇄ `xtool.yml`, tự nhận diện SDK iOS hoặc build qua SSH VPS / GitHub Actions.
  - **On-Device Mach-O `.dylib` Injector:** Giải nén bất kỳ file `.ipa` nào ngay trên iPhone/iPad, nhúng `.dylib` vào `Payload/<App>.app/Frameworks/`, vá trực tiếp header Mach-O 64-bit / Fat Binary (`LC_LOAD_DYLIB`), tùy chỉnh `CFBundleIdentifier` / `CFBundleDisplayName` và xuất ra `.ipa` mới không cần máy Mac.
- **Theos Tweak & Mod Menu Builder (`TheosBuildService`):**
  - Khởi tạo 1 chạm **Logos Tweak** hoặc **Floating Mod Menu HUD**, trợ lý quét tự động danh sách file nguồn điền vào `Makefile` (`_FILES`), hỗ trợ gói **`rootless` / `roothide` / `rootful`**.
  - Biên dịch ra `.deb` và `.dylib` qua 3 chế độ: Build Server cách ly Docker, SSH VPS cá nhân, hoặc đóng gói `.zip` kèm GitHub Actions workflow.

### 6. Thực thi Zero-Config, `SwiftTerm` & Remote SSH / SFTP (`Citadel`)
- **Zero-Config 1-Tap Run (`Cmd + R`):** Chạy hơn **30 ngôn ngữ** (C, C++20, Rust, Go, Java, C#, Python, Swift, Zig, PHP, Ruby, Lua, SQL, Haskell...) trực tiếp trên máy hoặc ưu tiên trình biên dịch thật trên VPS nếu đang nối SSH.
- **Thiết bị đầu cuối `SwiftTerm` (`xterm-256color`):**
  - Khi offline: Shell nội bộ hỗ trợ lệnh UNIX & Windows (`ls`/`dir`, `cd`, `cat`, `grep`, `tree`, `git`, `zip`/`unzip`, `curl`, `bg`, `ps`, `logs`, `keepalive`, `xtool`, `claude`, `opencode`).
  - Khi nối VPS: Tự động chuyển thành **Interactive Linux SSH PTY** (`vim`, `tmux`, `htop`, `pip3`, `gcc`, `gdb`).
- **SSH, SFTP & Port Forwarding:** Lưu mật khẩu/khóa trong **iOS Keychain** (có bộ nhớ dự phòng an toàn cho môi trường TrollStore), sinh khóa **Ed25519** 1 chạm, duyệt/sửa file SFTP trực tiếp, cài đặt nhanh toolchain VPS và **Port Forwarding (`localhost:<port>` ⇄ `VPS:<port>`)**.

### 7. Agentic Coding Assistant, Theme Studio, Open VSX & 7 Ngôn ngữ
- **AI Coding Agent linh hoạt:** Kết nối trực tiếp qua API Key cá nhân tới OpenAI, Anthropic Claude, Google Gemini, DeepSeek, OpenRouter, xAI Grok, Groq, Mistral, Qwen, Z.ai GLM, Ollama / LM Studio (mạng LAN) hoặc **Apple On-Device** (iOS 26+), hỗ trợ streaming SSE, tự cập nhật danh sách model qua `/models` và áp dụng thay đổi qua bảng **Diff Review (`Accept & Save` / `Reject`)**.
- **Theme Studio & Open VSX (`.vsix`):** Tích hợp sẵn 14+ bảng màu sáng/tối, trình tự phối màu cú pháp, và cài đặt thêm Color Themes / Snippets trực tiếp từ **Open VSX**.
- **Giao diện Đa ngôn ngữ:** Hỗ trợ chuyển đổi tức thì 7 ngôn ngữ bên trong ứng dụng (`Tiếng Việt`, `English`, `简体中文`, `日本語`, `한국어`, `Русский`, `Español`).

### 8. 8 Phân khu `v7.0.0 Pro Studios` (Mở từ Menu `•••` → `v7 Pro Studios` hoặc `Cmd + P`)

| Phân khu Studio | Tính năng nổi bật | Chế độ thực thi |
| :--- | :--- | :--- |
| **1. AI Pro Intelligence** | **Multi-Agent Pipeline** (Architect → Coder → Reviewer), **Background Task Queue**, **Local BM25 Semantic Search & Call Graph**, **Next-Edit Predictor**, **Workspace Rules** (`.3012rules` / `.cursorrules`), **Visual Design-to-Code 2-Pass Loop**, **Token & USD Quota Telemetry**. | Offline (BM25 / Call Graph / Rules / Telemetry) + BYO AI Provider |
| **2. Editor Pro & File Inspectors** | **Live Sticky Scroll Scope Header** ngay trên Editor, **Code Folding & Rainbow Brackets**, **Inline Color/Image Inspector**, **Project-Wide Regex Search & Replace** (Diff Preview + Checkpoint), **Bookmarks & TODO/FIXME Explorer**, **Vim Quick Motions**, **Dual-File Split Editor**, **Jupyter Notebook (`.ipynb`) Runner**, **Hex & Asset Studio** (Binary Hex Dump, PNG/JPEG/SVG Converter). | 100% Offline trên máy (+ SSH/Local Runner cho cell `.ipynb`) |
| **3. Git Pro & Collaboration** | **Visual Swim-Lane Commit Graph**, **Interactive Git Blame & Timeline Diff Compare**, **Git Stash Manager & `.gitignore` Generator**, **LAN Live Pair Coding** (Read/Write Invite trên Live Server), **GitHub Gist Publish & Import**. | Offline / LAN Live Server / SSH Git / GitHub REST API |
| **4. Debug, Test & Competitive Ops** | **DAP Breakpoints & Stack/Variable Inspector** (`pdb`/`gdb`/`lldb` + Offline Trace), **Multi-Framework Test Explorer & LCOV Coverage** (`pytest`, `jest`/`vitest`, `swift test`, `go test`, `cargo test`), **Live Structured Log Tail** (Docker / Journald / PM2 / JSON), **CP Stress Tester** (`main` vs `brute` vs `gen`). | Offline Parser / Trace + SSH VPS Execution |
| **5. DevOps, Cloud & Net/Crypto Belt** | **Docker & Compose Manager**, **VPS Systemd / PM2 / Disk / RAM Ops**, **Multi-DB Explorer** (PostgreSQL / MySQL / Redis / MongoDB + SQLite3 offline), **Cloud Deploy Trigger** (Vercel / Cloudflare / Railway / Render / Fly.io), **SFTP File Manager + `chmod` + SSH `ProxyJump` Generator**, **Offline Net/Crypto Belt** (TCP Probe, JWT Decoder, Cron Explainer, Base64/Hex/SHA-256/UUID/QR). | Offline (Net/Crypto/SQLite3/ProxyJump) + SSH VPS + BYO HTTPS Deploy Token |
| **6. Security Vault, Secret Scanner, CVE & Sync** | **Biometric Face ID / Touch ID / Passcode App Lock & App-Switcher Privacy Blur**, **Pre-Commit Secret Scanner** (Entropy + Regex), **Dependency CVE Auditor** (`OSV.dev` cho `package.json`, `requirements.txt`, `Cargo.toml`, `Package.resolved`, `go.mod`), **Cross-Device Safe Settings Sync** (tự động loại bỏ toàn bộ secret khi xuất/nhập JSON). | 100% Offline (Vault / Blur / Secret Scan / Sync) + Public `api.osv.dev` |
| **7. Productivity, Walkthroughs, 30s Tour & iPadOS Pro** | **Code Walkthrough Slide Deck** (`.3012/walkthrough.json`), **Pomodoro Focus Timer & Coding Analytics**, **Interactive 30-Second Onboarding Tour**, **iPadOS Multi-Window (`UIApplicationSupportsMultipleScenes`) + Kéo-Thả tệp từ Files.app** trực tiếp vào Workspace (kèm kiểm tra symlink/kích thước/bí mật). | 100% Offline trên thiết bị |
| **8. Open-Core Ecosystem & Showcase** | **Self-Hostable AI Gateway Connector** (Quota + `/models`), **Self-Hostable Cloud Linux Sandbox Broker Connector**, **Community Marketplace** (Theme / Skill / Template từ JSON công khai có xem trước), **Project Showcase Card Generator** (xuất ảnh PNG thống kê ngôn ngữ). | Offline (Showcase PNG) + BYO Self-Hosted HTTPS Endpoints |

---

## Quyền riêng tư

- **Không thu thập dữ liệu:** 3012 không chứa công cụ theo dõi, phân tích hay quảng cáo và không gửi mã nguồn về máy chủ trung gian ngoài lựa chọn của người dùng.
- **Lưu trữ thông tin xác thực:** API Key, mật khẩu VPS, khóa SSH và GitHub Token được lưu cục bộ trong **iOS Keychain** (hoặc vùng lưu trữ riêng trong sandbox khi cài qua TrollStore thiếu entitlement).
- **Dữ liệu AI & Build Server:** Khi dùng Coding Agent online hoặc Build Server Theos cộng đồng, dữ liệu được truyền trực tiếp tới nhà cung cấp / máy chủ bạn chọn (có hộp thoại xác nhận rõ ràng trước lần gửi đầu tiên).

---

## Phím tắt Bàn phím Cứng (Magic Keyboard / Bluetooth)

| Tổ hợp phím | Chức năng |
| :--- | :--- |
| `Cmd + S` | Lưu tệp hiện tại, tự động Format (nếu bật) và ghi mốc lịch sử phiên bản |
| `Cmd + Shift + F` | Định dạng mã nguồn (`Format Document`) theo ngôn ngữ tệp đang mở |
| `Cmd + R` | Chạy thông minh tệp/dự án hiện tại (`Live Server` / `Sandbox` / `Theos` / `xtool` / `SSH`) |
| `Cmd + P` | Mở bảng điều khiển lệnh & tìm mở nhanh tệp (`Command Palette`) |
| `Cmd + F` / `Cmd + G` | Mở thanh Tìm kiếm & Thay thế / Đi tới kết quả kế tiếp (`Ctrl + G`: Đi tới dòng) |
| `Cmd + /` | Bật hoặc tắt chú thích dòng theo ngôn ngữ |
| `Cmd + N` / `Cmd + O` | Tạo tệp mới nhanh / Mở tệp từ ứng dụng Files |
| `Cmd + W` / `Cmd + Shift + T` | Đóng tab đang mở / Mở lại tab vừa đóng |
| `Cmd + B` / `Cmd + I` / `Cmd + J` | Đóng/mở Sidebar trái / Coding Agent phải / Khay Terminal dưới |
| `Opt + ↑` / `Opt + ↓` | Đẩy dòng hoặc khối code đang chọn lên trên / xuống dưới |
| `Tab` | Chấp nhận đề xuất `Smart IntelliSense` hoặc `Ghost Completion` |

---

## Tự Biên dịch từ Mã nguồn (Build from Source)

Cấu hình target và phụ thuộc Swift Package Manager được quản lý khai báo qua [`project.yml`](project.yml) (**XcodeGen**).

### Yêu cầu môi trường
- macOS 15.0+ đi kèm **Xcode 16.0+**
- [**XcodeGen**](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

### Các bước biên dịch `3012-Unsigned.ipa`

```bash
# 1. Sao chép mã nguồn
git clone https://github.com/userlethekhoi/3012.git
cd 3012

# 2. Sinh tệp dự án Xcode từ project.yml
xcodegen generate

# 3. Tải các gói phụ thuộc Swift Package Manager
xcodebuild -resolvePackageDependencies -project App3012.xcodeproj -scheme App3012

# 4. Biên dịch bản Release cho iOS 15.0+ (arm64)
xcodebuild build \
  -project App3012.xcodeproj \
  -scheme App3012 \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath build \
  IPHONEOS_DEPLOYMENT_TARGET=15.0 \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  AD_HOC_CODE_SIGNING_ALLOWED=YES

# 5. Ký ad-hoc (tương thích TrollStore) & đóng gói thành 3012-Unsigned.ipa
mkdir -p Payload
cp -R build/Build/Products/Release-iphoneos/3012.app Payload/
codesign --force --deep --sign - --timestamp=none Payload/3012.app
zip -qry 3012-Unsigned.ipa Payload
```

---

## Cấu trúc Thư mục Dự án

```text
3012/
├── .github/workflows/
│   ├── build-ipa.yml                   # Pipeline CI/CD biên dịch 3012-Unsigned.ipa & phát hành GitHub Releases
│   └── build-server.yml                # CI kiểm thử môi trường Docker Build Server cho Theos
├── BuildServer/                        # Hạ tầng máy chủ biên dịch Theos cách ly bằng Docker (tùy chọn tự host)
├── Config/
│   └── AppIcon.svg                     # Nguồn vector gốc của biểu tượng ứng dụng
├── Resources/
│   └── Brand/
│       ├── 3012-banner.svg             # Banner vector ngang cho tài liệu dự án
│       ├── 3012-icon.svg               # Biểu tượng thương hiệu vector gốc
│       └── 3012-icon.png               # Biểu tượng squircle độ phân giải cao
├── Sources/
│   ├── App/
│   │   └── App3012Main.swift           # Điểm khởi chạy ứng dụng, Tab Strip, Split Bars & điều phối trung tâm
│   ├── Models/
│   │   ├── AIProviderModels.swift      # Hồ sơ nhà cung cấp AI, preset online/offline & thuật toán chọn model
│   │   ├── AppLocalization.swift       # Hệ thống 7 ngôn ngữ giao diện & component tương thích iOS 15+
│   │   ├── EditorThemeModel.swift      # Hệ thống bảng màu cú pháp, trình nhập Theme VS Code & tùy chọn
│   │   └── WorkspaceModels.swift       # Định nghĩa 64 ngôn ngữ, ánh xạ Tree-sitter & trạng thái Diff U/A/M/D
│   ├── Resources/
│   │   └── Assets.xcassets/            # Trọn bộ AppIcon chuẩn iOS/iPadOS (iPhone/iPad/Marketing)
│   ├── Services/
│   │   ├── AIAgentService.swift        # Quản lý hồ sơ AI, CLI agent trong Terminal & luồng áp dụng Diff
│   │   ├── AIProviderClient.swift      # Khám phá model & streaming SSE (OpenAI, Claude, Gemini, Apple On-Device)
│   │   ├── AIWorkspaceIndexCore.swift  # Local BM25 Semantic Index, Call Graph, Next-Edit, Rules & Token Telemetry
│   │   ├── BiometricVaultService.swift # Khóa Face ID / Touch ID / Passcode & lớp phủ Privacy Blur khi chuyển app
│   │   ├── CodeFormatterService.swift  # Bộ định dạng mã nguồn theo ngôn ngữ (Offline + SSH VPS)
│   │   ├── CodeIntelligenceService.swift # Smart IntelliSense, Ghost Text, Emmet & Inline Diagnostics
│   │   ├── CodeRunnerService.swift     # Bộ định tuyến thực thi Zero-Config cho hơn 30 ngôn ngữ
│   │   ├── DebugAndTestingCore.swift   # Lõi phân tích DAP, Test/LCOV, Structured Log Tail & CP Stress Tester
│   │   ├── DevOpsAndNetCore.swift      # Lõi Docker, VPS Ops, Multi-DB, Cloud Deploy, SFTP/ProxyJump & Net/Crypto
│   │   ├── EcosystemMarketplaceCore.swift # Lõi AI Gateway, Cloud Sandbox Broker, Marketplace & Showcase Card
│   │   ├── EditorProToolsCore.swift    # Lõi Folding, Sticky Scroll, Regex Replace, Notebook (.ipynb), Hex & Vim
│   │   ├── ExtensionStoreService.swift # Tích hợp Open VSX API & giải nén gói .vsix (ZIPFoundation)
│   │   ├── FileTimelineAndArchiveService.swift # Lưu 20 mốc lịch sử tệp & nhập/xuất dự án .zip
│   │   ├── GitHubGistAndCollabService.swift # LAN Live Pair Coding & GitHub Gist Publish/Import
│   │   ├── GitProCore.swift            # Lõi Swim-Lane Commit Graph, Blame, Stash & .gitignore Generator
│   │   ├── GitService.swift            # Quản lý phiên bản cục bộ, GitHub REST Clone/Push & Remote Git
│   │   ├── KeychainVault.swift         # Lưu trữ Keychain + Fallback cho TrollStore & sinh khóa Ed25519
│   │   ├── LiveServerService.swift     # Máy chủ HTTP + WebSocket (:5500) & Hot-Reload
│   │   ├── LocalDaemonService.swift    # Bộ chạy ngầm cục bộ, Keep-Alive & Telegram Bot Adapter
│   │   ├── MultiAgentOrchestratorService.swift # Điều phối Multi-Agent Pipeline, Task Queue & Visual Design Loop
│   │   ├── OnDeviceAgentService.swift  # On-Device Autonomous AI Agent (10 công cụ + ma trận 4 mức quyền)
│   │   ├── ProductivityAndWalkthroughCore.swift # Lõi Walkthrough Slides, Pomodoro, Tour 30s & Drop Import Policy
│   │   ├── SecurityAndSyncCore.swift   # Lõi Secret Scanner, OSV.dev CVE Auditor & Secret-Safe Settings Sync
│   │   ├── SSHWorkspaceService.swift   # Kết nối Citadel SSH/SFTP, cài đặt Toolchain & Port Forwarding
│   │   ├── TheosBuildService.swift     # Khởi tạo & biên dịch dự án Theos Tweak / Mod Menu (.deb / .dylib)
│   │   ├── WorkspaceManager.swift      # Quản lý cây tệp, mở file/thư mục ngoài, đa tab, ghim tab & tìm kiếm
│   │   └── XtoolBuildService.swift     # xtool Studio, đồng bộ Package.swift/xtool.yml & nhúng .dylib vào .ipa
│   └── Views/
│       ├── Components/IDEVectorIcons.swift # Biểu tượng ngôn ngữ file chuẩn VS Code Seti & vector nội bộ
│       ├── Editor/
│       │   ├── ProCodingAccessoryBar.swift # Bàn phím phụ 2 hàng, Trackpad, mũi tên lặp & Flick Keys
│       │   └── RunestoneEditorView.swift   # Cầu nối UIKit TextView 120Hz, Ghost Text & HighlightedRange
│       ├── Panels/
│       │   ├── AIAgentSidePanel.swift      # Khung hội thoại Agent streaming realtime & bảng duyệt Diff
│       │   ├── AIProIntelligenceSheet.swift # Studio AI Pro: Multi-Agent Swarm, Queue, BM25 Index & Token/$
│       │   ├── AIProviderSettingsSheet.swift # Quản lý nhà cung cấp AI, API Key & danh sách model
│       │   ├── BottomConsolePreviewPanel.swift # Khung Terminal, Output, Problems & Live Preview DevTools
│       │   ├── CommandPaletteSheet.swift   # Bảng điều khiển lệnh nhanh & mở tệp tức thì
│       │   ├── DebugTestOpsSheet.swift     # Studio DAP Debugger, Test Explorer, Live Log Tail & CP Stress
│       │   ├── DevOpsCloudStudioSheet.swift # Studio Docker, VPS Ops, Multi-DB, Cloud Deploy, SFTP & Net/Crypto
│       │   ├── EcosystemMarketplaceSheet.swift # Studio AI Gateway, Cloud Linux Broker, Marketplace & Showcase
│       │   ├── EditorProToolsSheet.swift   # Studio Project Search/Replace, Bookmarks/TODOs, Fold/Colors/Vim
│       │   ├── FileInspectorsView.swift    # Dual-File Split Editor, Jupyter Notebook (.ipynb) & Hex/Asset Studio
│       │   ├── GitProStudioSheet.swift     # Studio Git Commit Graph, Blame, Stash/.gitignore, Pair & Gist
│       │   ├── LocalDaemonManagerSheet.swift # Giao diện quản lý tiến trình JS cục bộ & Bot Telegram trên máy
│       │   ├── MarkdownMermaidPreviewView.swift # Trình kết xuất Markdown & sơ đồ Mermaid trực tiếp
│       │   ├── ProductivityAndTourSheet.swift # Studio Walkthrough, Pomodoro, Tour 30s & iPadOS Drop Importer
│       │   ├── SecurityVaultSyncSheet.swift # Studio Biometric Vault, Secret Scanner, CVE Audit & Settings Sync
│       │   ├── SwiftTermTerminalContainer.swift # Thiết bị đầu cuối Xterm-256color, SSH PTY & Local Shell
│       │   ├── SymbolAndTimelineSheets.swift # Danh sách hàm, lịch sử tệp, Theme Studio & chọn ngôn ngữ
│       │   ├── TheosBuilderSheet.swift     # Giao diện tạo & build dự án Theos (.deb / .dylib)
│       │   └── XtoolBuilderSheet.swift     # Giao diện xtool Studio & nhúng .dylib vào .ipa trên thiết bị
│       ├── Settings/SettingsAndThemesSheet.swift # Giao diện cài đặt trình soạn thảo, phông chữ & ngôn ngữ
│       └── Sidebar/LeftExplorerDrawer.swift # Ngăn kéo 5 phân hệ (Explorer, Search, Git, SSH, Open VSX)
├── LICENSE                             # Toàn văn giấy phép mã nguồn mở GNU AGPLv3
├── NOTICE                              # Thông báo bản quyền & phụ thuộc mã nguồn mở
└── project.yml                         # Đặc tả cấu hình dự án XcodeGen & phụ thuộc SPM
```

---

## Bản quyền, Quyền Tác giả & Giấy phép Mã nguồn (GNU AGPLv3)

**Copyright (c) 2026 Le The Khoi (GitHub: [@userlethekhoi](https://github.com/userlethekhoi) • Telegram: [@coder_009](https://t.me/coder_009)).**

Mã nguồn, kiến trúc hệ thống và bộ nhận diện thương hiệu của dự án **3012** được phát hành theo giấy phép [**GNU Affero General Public License v3.0 (AGPL-3.0)**](LICENSE).

### Các điều khoản bắt buộc khi Fork, Sử dụng hoặc Phát triển Phái sinh

1. **Tôn trọng và Giữ nguyên Quyền Tác giả (`Attribution & Copyright Notice`):**
   - Bắt buộc giữ nguyên toàn bộ thông báo bản quyền gốc (`Copyright (c) 2026 Le The Khoi`), tệp [`LICENSE`](LICENSE), và ghi nhận rõ nguồn gốc từ [`github.com/userlethekhoi/3012`](https://github.com/userlethekhoi/3012).
   - Nghiêm cấm hành vi xóa tên tác giả, gỡ bỏ thông tin bản quyền hoặc mạo nhận quyền sở hữu gốc.
2. **Bắt buộc Công khai Toàn bộ Mã nguồn (`Disclose Full Source`):**
   - Mọi bản fork, bản sửa đổi, bản đóng gói lại (`.ipa`) hoặc bản triển khai dưới dạng dịch vụ qua mạng (Điều 13 của AGPL-3.0) đều **bắt buộc phải công khai 100% mã nguồn hoàn chỉnh** kèm cấu hình biên dịch miễn phí cho người dùng.
3. **Kế thừa Cùng Giấy phép (`Same License — AGPL-3.0`):**
   - Sản phẩm phái sinh phải tiếp tục phát hành dưới giấy phép **GNU AGPLv3**, không được phép đóng nguồn (*Closed-Source / Proprietary*).
4. **Minh bạch Lịch sử Thay đổi (`State Changes`):**
   - Mọi tệp mã nguồn có chỉnh sửa so với bản gốc phải ghi rõ nội dung thay đổi.

| Phạm vi | Quy định theo GNU AGPL-3.0 |
| :--- | :--- |
| **Được phép** | Nghiên cứu, học tập, fork, chỉnh sửa và đóng góp *Pull Request* cho dự án mở. |
| **Nghĩa vụ bắt buộc** | Giữ nguyên tên tác giả gốc • Đính kèm [`LICENSE`](LICENSE) • Công khai 100% mã nguồn bản fork/sửa đổi dưới `AGPL-3.0` • Ghi rõ thay đổi. |
| **Nghiêm cấm** | Đóng nguồn sau khi dùng mã nguồn • Xóa thông tin tác giả • Phân phối `.ipa` hoặc dịch vụ phái sinh mà che giấu mã nguồn thực tế. |

> **Lưu ý về Thương hiệu & Cấp phép Riêng:** Tên gọi **3012** và bộ biểu tượng thương hiệu trong `Resources/Brand/` thuộc quyền sở hữu của tác giả; các bản fork độc lập cần ghi rõ là phiên bản phái sinh từ **3012**. Mọi nhu cầu sử dụng thương mại đóng nguồn ngoài phạm vi `AGPL-3.0` cần có văn bản chấp thuận từ tác giả [@userlethekhoi](https://github.com/userlethekhoi).
