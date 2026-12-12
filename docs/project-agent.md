# Project Agent — 3012 v5.6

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
