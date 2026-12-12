# Project Agent — 3012 v5.7

Mở biểu tượng Project Agent cạnh thanh chọn model, hoặc gõ `/memory`, `/checkpoints`, `/test` trong chat.

## Bộ nhớ project

- Mỗi thư mục project có bộ nhớ cục bộ riêng: mục tiêu, kế hoạch, quyết định, ghi chú và 30 sự kiện gần đây (yêu cầu, phản hồi, thay đổi đã áp dụng, kết quả test).
- Chọn **Lưu bộ nhớ / Save memory** sau khi chỉnh ghi chú. Giới hạn: mục tiêu 2.000 ký tự; mỗi phần kế hoạch/quyết định/ghi chú 4.000 ký tự. Nội dung vượt giới hạn bị từ chối, không ghi đè ghi chú đã lưu.
- Context project được đưa lại vào yêu cầu khi đổi model: tối đa 10.000 ký tự, hoặc 2.000 cho Apple On-Device. Đây là bộ nhớ có giới hạn, không phải toàn bộ lịch sử vô hạn.
- Chat mới vẫn giữ bộ nhớ project. Phiên chat được lọc theo project; chọn một phiên lịch sử cũ chưa gán sẽ gán phiên đó cho project hiện tại.
- Bộ nhớ lưu trong Application Support, ngoài cây source và được gửi tới nhà cung cấp AI đang chọn khi chat. Chỉ giữ thông tin bạn muốn dùng làm context.

## Checkpoint nhiều file

**Accept & Save** và **Accept All** tạo journal trước khi ghi source. Accept All thuộc một checkpoint, có thể khôi phục cả lượt trong bảng Project Agent.

Trước khi khôi phục, app kiểm tra toàn bộ file: nếu file có thay đổi mới ngoài hai phiên bản đã biết, app từ chối khôi phục cả lượt. Khi lỗi ghi giữa lượt, app thử rollback các file đã ghi. Journal được giữ để phục hồi nếu app bị đóng hoặc rollback chưa hoàn tất.

Giữ 10 checkpoint hoàn tất gần nhất. Checkpoint chưa hoàn tất luôn được giữ và cần khôi phục trước khi áp dụng lượt AI tiếp theo. Mỗi lượt tối đa 100 file, 2 MiB văn bản/file, 16 MiB tổng dữ liệu trước/sau. Editor tạm chỉ đọc và các thay đổi PC Sync đến được hoãn trong lúc giao dịch.

Checkpoint bảo vệ source local; ghi ra Files/iCloud/VPS là thao tác đồng bộ riêng và lỗi đồng bộ vẫn được báo.

## Agent chạy test qua SSH

1. Kết nối VPS trong 3012 và xác nhận fingerprint máy chủ.
2. Yêu cầu Agent đề xuất lệnh kiểm thử. Agent có thể trả `<test_command>…</test_command>`; chọn **Duyệt SSH test**. Áp dụng hoặc bỏ qua các diff đang chờ trước khi dùng đề xuất test.
3. Hoặc mở `/test` để sửa lệnh gợi ý theo project. Ví dụ Node: `npm ci && npm test`; Python: chọn lệnh cài phụ thuộc và test phù hợp dự án.
4. Đọc lệnh và xác nhận **Chạy / Run**. App lưu source và chụp bản sao, rồi upload SFTP vào thư mục `/tmp/3012-agent.*` mới trên VPS.
5. Xem exit code và log thực tế. Khi bật **Gửi kết quả cho Agent**, kết quả được đưa vào chat để Agent phân tích và đề xuất sửa; các sửa đổi vẫn cần Accept.

VPS Linux cần `sh`, GNU `timeout`, `tail`, `mkfifo` và toolchain/phụ thuộc phù hợp. Source snapshot tối đa 500 file, 2 MiB/file, 20 MiB tổng. App bỏ cache, symlink, `.env`/`.env.*` và một số tệp khóa/chứng chỉ; đây không phải bộ quét bí mật tổng quát. Không upload thư mục node_modules/.venv; bổ sung lệnh cài phụ thuộc nếu cần. Quyền executable của script được giữ khi upload.

Lệnh chạy bằng quyền tài khoản SSH, trong bản sao thư mục, **không phải OS sandbox**. Deadline test 180 giây (thêm thời gian dừng/thu log ngắn); log giữ tối đa 64 KiB cuối. Thư mục tạm được dọn khi kết nối còn dùng được. Nếu mất kết nối, thư mục tạm có thể còn trên VPS. Kết quả áp dụng cho snapshot được upload, không chứng minh các thay đổi mới gõ sau đó đã qua test.

## Kiểm thử phát triển

Bộ core regression dùng Foundation, chạy trên macOS với lệnh trong `.github/workflows/build-ipa.yml`. Trên Linux, cùng bộ này chạy thêm shell thật để kiểm tra exit code lỗi, quoting, giới hạn log và timeout. Build Actions xác nhận biên dịch iOS và đóng gói IPA; vẫn cần kiểm thử Files/iCloud, SSH và giao diện trên thiết bị thật.


## Agent tự động trên VPS (v5.7)

Mở Project Agent cạnh bộ chọn model; mục **Agent tự động • VPS** nằm đầu bảng.

1. Kết nối VPS Linux có Python **3.10+**, Bash và `nohup`; xác nhận SSH fingerprint. Dùng tài khoản SSH riêng có quyền phù hợp. Toolchain test phải có sẵn hoặc nằm trong lệnh cài/test bạn duyệt.
2. Chọn provider **OpenAI-compatible dùng HTTPS**, model có quyền truy cập và API key của bạn. Các định dạng Anthropic/Gemini native, Responses, custom POST và đăng nhập subscription chưa được worker hỗ trợ trong bản này.
3. Nhập mục tiêu, lệnh test (ví dụ `npm ci && npm test`), giới hạn 4–24 lượt; đọc và xác nhận gửi source/API key đến VPS đã chọn. Mỗi lượt model tối đa 8192 output token; dùng quota/chi phí của tài khoản bạn.
4. App upload snapshot có giới hạn như SSH test vào `$HOME/.cache/3012-agent/job.*`. Worker có tool list/read/search/write/delete và chạy đúng lệnh test đã duyệt; Agent không tự chọn lệnh shell khác. Snapshot là working copy, **không phải OS sandbox**: code/test vẫn chạy bằng quyền SSH và có thể truy cập tài nguyên khác của tài khoản đó.
5. Worker dùng khóa riêng cho job, chạy độc lập SSH/điện thoại, tối đa 20 phút (có thêm thời gian kết thúc request API đang chờ); mỗi test tối đa 180 giây. Chuyển app/khóa máy sau khi giao việc xong không làm worker dừng. Upload chưa xong thì chưa có bảo đảm tác vụ đã được giao.
6. Mở lại cùng project, kết nối cùng SSH profile và chọn **Cập nhật / Reconnect & refresh**. Theo dõi hoạt động, exit code và log; không cần giữ sheet mở. Chưa có push notification hoặc polling liên tục trong bản này. **Retry submission** dùng lại chính job và khóa tiến trình, không tạo job mới hoặc chạy lại job đã kết thúc.
7. Xem diff rồi **Apply with checkpoint**: chỉ áp dụng khi tất cả bản local còn khớp baseline; nếu bạn đã sửa file đó, app dừng để giữ phần mới. Apply ghi thay đổi local qua checkpoint; đồng bộ VPS/iCloud theo cơ chế workspace hiện có. Không gọi kết quả test cũ là kiểm chứng cho code mới sửa sau snapshot.
8. Có thể yêu cầu hủy; refresh để xác nhận worker dừng. Một request model đang chờ có thể mất đến 60 giây. Khi VPS reboot/worker bị kill, refresh đánh dấu interrupted và giữ source để xem; chưa hỗ trợ tiếp tục nguyên tiến trình sau reboot.
9. Sau khi giữ kết quả cần thiết, chọn **Remove task** để xóa source/log/result trên VPS và journal local. Chỉ cho xóa khi worker đã dừng. Mỗi project giữ một task đang theo dõi; hoàn tất/xóa task trước khi giao việc mới.

API key lưu trong config của job riêng tư trên VPS (thư mục 0700, config 0600), không nằm trong source snapshot hoặc journal local. Worker xóa config khi kết thúc bình thường/lỗi/hủy và khi phát hiện tiến trình đã ngừng qua refresh. Nếu host tắt đột ngột hoặc upload bị ngắt, config có thể còn cho đến lần refresh/dọn task; không gửi key đến VPS không tin cậy. Thư mục source/result được giữ để reconnect; người dùng chủ động xóa sau khi dùng.

Thay đổi tối đa 100 file, 2 MiB văn bản/file, tổng kết quả 16 MiB; đọc module/source/context/log đều có budget. Worker kiểm tra bản source cuối bằng lệnh test thật, trạng thái `completed` nghĩa là vòng chạy đã kết thúc và test cuối exit 0; vẫn xem summary để biết mục tiêu có phần chưa hoàn thành do giới hạn lượt. Test fail hiện `needsReview`, không coi lời model là bằng chứng test xanh. Lỗi lớn giữ source trên VPS để phục hồi thủ công.

## JavaScript require / CommonJS

Local Run hỗ trợ `require('./math')`, `.js`/`.cjs`, JSON, thư mục `index.js`, `package.json main` và package JS thuần đã có trong `node_modules`; có cache và xử lý dependency vòng. Module nằm trong project được cấp quyền; tối đa 128 module / 8 MiB source. Đây là CommonJS cơ bản, chưa phải toàn bộ quy tắc Node (`exports` conditions/ESM/native addons).

JavaScriptCore không có các API Node như `fs`, `readline`, `process`, timer/event loop đầy đủ hoặc native addon. Với các API này dùng Node.js trên VPS. Run JS qua SSH giờ upload các file source của project để relative require hoạt động, kèm stdin và deadline/log cap. `node_modules` không upload/cài tự động: dự án cần npm dependencies có thể dùng workspace terminal hoặc VPS Agent với lệnh install/test được duyệt.

HTML chạy trong trình duyệt không tự có `require`: dùng ES module phù hợp trình duyệt hoặc bundler của dự án. Không thêm giả lập `require` vào trang Live Server để che việc thiếu Node runtime.


## Chạy các ngôn ngữ và giới hạn runtime (v5.7)

Mọi Run qua SSH dùng chung snapshot nhiều file, giữ đường dẫn và quyền executable, truyền stdin, timeout 180 giây/log cap và exit code thật. Python thêm project root vào PYTHONPATH; Ruby/Perl thêm đường dẫn module; Lua tìm module trong root/thư mục script; Java biên dịch class tham chiếu với sourcepath/package; Go chạy package thay vì chỉ một file; Rust mod đọc được source đi kèm. Fish dùng Fish, Zsh dùng Zsh khi nhận diện shebang/đuôi file; TypeScript dùng tsx đã cài, không âm thầm npx tải package mỗi lần Run.

Có 36 tuyến executable được kiểm tra tạo command. Bộ fixture thực thi 24 tình huống trên 16 ngôn ngữ: Python, JavaScript, C, C++, Perl, Ruby, PHP, Lua, Bash, Fish, SQL, Go, Rust, Java, C#, Swift; gồm module/header nhiều file, đường dẫn Unicode/dấu nháy, stdin và lỗi compile/import/exit. Các runtime khác đã rà tuyến và kiểm tra báo thiếu runtime, chưa được coi là đã chạy E2E chỉ vì editor có syntax highlighting.

- Snapshot không mang node_modules/.venv/cache và một số tệp bí mật. Dependencies hệ thống phải có sẵn; thư viện project cần cài trong môi trường VPS hoặc dùng lệnh install/test được duyệt của Agent.
- C/C++ nhiều translation unit, CMake/Make, .NET SDK project, Kotlin nhiều module và build đặc thù cần build command của project; Run file không tự đoán mọi target. C# file dùng mcs/mono; Objective-C Foundation/UIKit không mặc định có trên VPS Linux. Rust Cargo/Swift Package/Go module dùng toolchain tương ứng khi nhận diện.
- Runner cloud Godbolt/Wandbox là tuyến **một file**; không chứa toàn bộ project hoặc dependencies riêng. Objective-C không còn bị gửi nhầm cho compiler C; Fish không gửi sang Bash. Định dạng cấu hình/markup hoặc ngôn ngữ chưa có runner báo rõ chưa chạy, không báo thành công giả.
- Runner riêng phải trả `{ "output": "...", "exitCode": 0 }` (hoặc `exit_code`). HTTP lỗi, response thiếu exit code hoặc lỗi parse được báo thất bại/chưa xác minh; app không tự gửi source sang dịch vụ public sau lỗi runner riêng.
- Daemon trên iPhone chỉ thực thi JS/CommonJS với API được cung cấp. Đã bỏ adapter lấy vài mẫu trong file Python để sinh bot JavaScript, vì cách đó không chạy chương trình Python thật. Bot Python cần VPS/Python thật. iOS vẫn có thể suspend/kill local daemon.

Build CI kiểm chứng biên dịch/gói iOS và fixture runtime; vẫn cần thử UI, quyền Files/iCloud và SSH trên iPhone/VPS thật. Không có cam kết mọi project/framework hoặc mọi phiên bản hệ điều hành sẽ không bao giờ phát sinh lỗi.


## Logo provider/model trong AI Chat

Logo vector được đóng gói sẵn cho 18 thương hiệu, hiện ở header chat, danh sách provider và câu trả lời. Mỗi câu trả lời mới lưu tên provider/logo lúc tạo; đổi model không đổi nhận diện lịch sử. Tin cũ suy ra logo từ model ID khi nhận diện được, nếu không dùng biểu tượng chung.

Cấu hình AI → provider → **Logo hiển thị** cho phép chọn riêng Codex, Antigravity, Claude hoặc thương hiệu phù hợp với kết nối tự cấu hình. Chọn logo không thêm quyền API, không đăng nhập subscription và không cài runtime mới; endpoint/giao thức vẫn phải được cấu hình đúng. Dùng chế độ Automatic để nhận diện preset/model sẵn có. Tên/logo thuộc các chủ sở hữu tương ứng; nguồn/giấy phép icon được lưu kèm trong app.


## Python — bổ sung v5.7.1

- Ô stdin trong Output hỗ trợ nhiều dòng: nhập dữ liệu cho từng lần `input()` trước khi Run. Đây là batch input; để nhập tương tác khi chương trình đang chạy, dùng terminal SSH thực tế.
- `.ipynb` là JSON notebook, được tô màu JSON và không bị gửi thẳng cho Python interpreter. Xuất cell code sang `.py` hoặc dùng Jupyter trên VPS. `.pyi` là type stub, không phải chương trình chạy trực tiếp.
- Không còn tự đổi luồng chạy Python chỉ vì nội dung chứa tên thư viện bot/polling. Lệnh local `python file.py` chạy qua runner; `python -m/-c/pip` cần terminal SSH đầy đủ, được báo rõ thay vì nhận nhầm module/code thành tên file.
- VPS Toolchain Setup bổ sung gói venv cho Python. Với dependencies riêng trên Ubuntu, nên tạo venv (ví dụ `python3 -m venv .venv && .venv/bin/python -m pip install -r requirements.txt && .venv/bin/python -m pytest`) bằng lệnh Agent bạn duyệt. Đây là ví dụ: cần chọn đúng test framework và bổ sung dependency test của project; không tự cài mọi package vào Python hệ thống.
- Đã thử cloud Python thực tế với print/input nhiều dòng/Unicode và lỗi syntax/missing package. Kết quả đó không chứng minh sandbox cloud có mọi package ngoài; thư viện/project nhiều file ưu tiên VPS.

- Kiểm tra phản hồi “mở Python nhưng chạy nội dung khác”: Run không còn build Theos khi đang chọn Python/JS/README chỉ vì cùng project. Callback editor bị chặn trong lúc nạp state mới; state cũ hoàn tất trễ không được áp dụng sang tab mới. Run chụp cố định project/entry, và dòng `[Run]` hiển thị đường dẫn tương đối để phân biệt file trùng tên. Đây là các đường lỗi xác định từ source; chưa có bản ghi thiết bị để khẳng định chính xác trường hợp người dùng đã gặp.

- Nút Run thường bỏ qua cache kết quả phía app, tránh hiện lại output của lượt trước khi người dùng muốn chạy lại. Khi một Run vẫn đang chạy, thao tác Run tiếp chuyển về Output của lượt đó; không trộn hai lượt. Backend cloud vẫn có chính sách cache/hạn mức riêng của dịch vụ.
