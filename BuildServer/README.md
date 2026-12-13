# Build Server Theos trên VPS 2 GB RAM

Cấu hình này dành cho **Ubuntu 24.04 x86_64, 2 vCPU, 2 GB RAM, ổ đĩa 30 GB**. Máy phù hợp để bắt đầu phục vụ các dự án Theos nhỏ, chạy từng build và cho các yêu cầu còn lại xếp hàng. Chưa có số đo tải trên VPS này; cần thử dự án đại diện trước khi tăng số người dùng hoặc số build đồng thời.

Kiểm tra thực tế ngày **02/12/2026**: domain `build.kaydus.xyz` trả BuildServer v2.0.1, profile VPS nhỏ; HelloTweak (4 file, 725 byte nguồn) build rootless qua CAS thành công trong **21,3 giây**, tải được cả `.deb` và `.dylib`, khớp dung lượng API và định dạng ar/Mach-O. Đây là một lần thử dự án nhỏ, chưa phải số đo tải nhiều người dùng hoặc cam kết thời gian build cho dự án khác.

## Áp dụng cấu hình

### Cài lại trên VPS mới từ máy Windows

Gói `3012-buildserver-setup.tar.gz` chứa thư mục `BuildServer` cùng bản vá local; không cần đợi push lên GitHub. Thay `IP_VPS_MOI` và tài khoản SSH cho đúng máy. Ví dụ dưới đây dùng `root`, cổng SSH mặc định `22`.

Trên **Windows PowerShell**:

```powershell
scp "C:\3012\build\server-setup\3012-buildserver-setup.tar.gz" root@IP_VPS_MOI:~/
ssh root@IP_VPS_MOI
```

Sau khi vào **Ubuntu trên VPS mới**:

```bash
mkdir -p ~/3012-setup
tar -xzf ~/3012-buildserver-setup.tar.gz -C ~/3012-setup
cd ~/3012-setup
sudo bash BuildServer/install.sh --small-vps --source-dir "$PWD"
```

Bộ cài chuẩn bị Docker, Theos/compiler/SDK và dịch vụ `3012-build`. Ở bước `6/6`, **nhấn Enter để tạm bỏ qua tunnel**. Kiểm tra máy mới trước khi chuyển lưu lượng:

```bash
curl -fsS http://127.0.0.1:8787/v1/health
sudo systemctl status 3012-build --no-pager
```

Health cần có `"ok": true`, `"version": "2.0.1"`, `"capacity": 1` và `"makeJobs": 1`. Đây là kiểm tra API, chưa thay thế build thử Docker thực tế.

### Chuyển tunnel `3012-build` sang máy mới

1. Trên VPS cũ, đợi `queued` và `running` về `0` trong health, rồi dừng **connector đang phục vụ tunnel 3012-build**. Nếu connector đó dùng dịch vụ systemd `cloudflared`, chạy `sudo systemctl stop cloudflared` trên **VPS cũ**. Nếu máy cũ đã bị xóa/tắt thì bỏ qua bước này.
2. Trong Cloudflare, vào **Networking → Tunnels → 3012-build → Add a replica**, chọn Linux/Debian `64-bit`. Lấy lệnh `sudo cloudflared service install ...` và chạy trên **VPS mới**; bộ cài đã cài sẵn binary `cloudflared`. Token dùng trực tiếp trong terminal, không cần gửi vào chat.
3. Giữ hostname `build.kaydus.xyz`, service **HTTP `localhost:8787`**. Giữ nguyên bản ghi CNAME trỏ tới tunnel; không thay bằng IP VPS.
4. Trên máy mới, kiểm tra:

```bash
sudo systemctl is-active cloudflared
curl -fsS https://build.kaydus.xyz/v1/health
```

Cloudflare cần hiển thị connector mới **Healthy**; health qua tên miền cần phản hồi đúng v2.0.1 và cấu hình VPS nhỏ. Sau đó build thử `HelloTweak` từ app và tải được `.deb`/`.dylib` để xác nhận toàn bộ luồng.

Nếu dịch vụ `cloudflared` cũ chỉ phục vụ máy chủ build này, sau khi chuyển thành công hãy chạy `sudo systemctl disable cloudflared` trên **VPS cũ** để nó không tự kết nối lại sau reboot. Nếu dùng chung cho ứng dụng khác, cần tách connector thay vì tắt toàn bộ dịch vụ. Khi cần quay lại máy cũ, dừng connector mới trước rồi bật lại connector cũ.

Hàng đợi và trạng thái job nằm trong bộ nhớ từng tiến trình: không giữ hai VPS độc lập cùng nhận lưu lượng cho tunnel này. Việc chuyển connector có một khoảng gián đoạn ngắn; cache `.theos` của máy mới bắt đầu lại nếu chưa được chuyển dữ liệu.

### Nếu bước cài Cloudflare Tunnel thất bại

Không cần build lại Docker/Theos. Trong Cloudflare, bấm **nút Copy** ở cuối dòng **Install as service** để lấy đầy đủ lệnh; không bôi đen sao chép phần token đang bị che bằng dấu `***`. Chạy lệnh đã sao chép trực tiếp trên VPS mới để xem lỗi gốc. Token giữ trong terminal, không đưa vào ảnh/log gửi hỗ trợ.

Nếu cần lấy log dịch vụ, lệnh sau che các token bắt đầu bằng `eyJ` trước khi in:

```bash
sudo journalctl -u cloudflared -n 30 --no-pager -o cat | sed -E 's@eyJ[A-Za-z0-9_./+=-]+@[REDACTED]@g'
```

Bản cài mới cũng hiển thị lỗi cài dịch vụ đã che token, thay vì chỉ báo chung là token sai. Lỗi `service already installed`, lỗi kết nối mạng và token không hợp lệ cần được xử lý theo thông báo thực tế.

### Tunnel lặp timeout khi QUIC thất bại nhưng HTTP/2 hoạt động

Nếu log cho thấy `UDP Connectivity ... FAIL`, `TCP Connectivity ... PASS`, nhưng thực tế vẫn có `Initial protocol quic` và `Failed to dial a quic connection`, ép riêng dịch vụ này dùng HTTP/2. Đây là cấu hình transport được [Cloudflare hỗ trợ](https://developers.cloudflare.com/tunnel/reference/run-parameters/#protocol); không cần đổi token hay DNS. Chỉ áp khi log xác nhận tình huống trên, không bật mặc định cho mọi VPS.

Thực hiện bước dừng connector trên VPS cũ như quy trình chuyển máy ở trên trước khi bật connector mới. Trên VPS mới:

```bash
sudo systemctl stop cloudflared
sudo mkdir -p /etc/systemd/system/cloudflared.service.d
printf '[Service]\nEnvironment="TUNNEL_TRANSPORT_PROTOCOL=http2"\n' | sudo tee /etc/systemd/system/cloudflared.service.d/99-http2.conf >/dev/null
sudo systemctl daemon-reload
sudo systemctl reset-failed cloudflared
sudo systemctl restart cloudflared
sudo systemctl is-active cloudflared
sudo journalctl -u cloudflared -n 30 --no-pager -o cat | sed -E 's@eyJ[A-Za-z0-9_./+=-]+@[REDACTED]@g'
curl -fsS --max-time 20 https://build.kaydus.xyz/v1/health
```

Xác nhận dịch vụ `active`, log mới có `Registered tunnel connection` với `protocol=http2`, và health public trả v2.0.1 / capacity 1. Không tăng timeout systemd để che lỗi kết nối. Cấu hình trên dùng biến môi trường; nếu unit đã đặt rõ `--protocol quic` trên dòng lệnh, cần sửa cờ đó vì tham số dòng lệnh ưu tiên hơn biến môi trường. Để quay lại chọn giao thức tự động, xóa riêng `99-http2.conf`, chạy `daemon-reload` và khởi động lại dịch vụ.

### Cập nhật từ checkout có sẵn

Đưa bản mã nguồn đã chứa các thay đổi này lên VPS, mở thư mục gốc của checkout rồi chạy:

```bash
sudo bash BuildServer/install.sh --small-vps --source-dir "$PWD"
```

`--source-dir` dùng đúng mã nguồn trong checkout hiện tại, không tải lại GitHub `main`. Lệnh cập nhật dịch vụ và khởi động lại `3012-build`, nên chọn lúc không có build đang chạy. Không dùng lệnh tải script từ GitHub cho bản sửa chưa được push lên repository.

Cài mới trên máy có RAM không quá **3072 MiB** sẽ tự chọn profile VPS nhỏ. Với bản cài đã có `/etc/3012-build.env`, dùng `--small-vps` để áp profile; các thiết lập ngoài profile được giữ lại.

| Thiết lập | Giá trị |
| --- | --- |
| Build đồng thời | `BUILD_CONCURRENCY=1` |
| RAM tối đa mỗi container | `BUILD_MEMORY=1g` |
| CPU tối đa mỗi container | `BUILD_CPUS=1.5` |
| Luồng `make` | `BUILD_MAKE_JOBS=1` |
| Thời gian tối đa mỗi build | `BUILD_TIMEOUT_SEC=300` |
| Độ dài hàng đợi | `BUILD_MAX_QUEUE=10` |
| Mục tiêu dọn cache CAS / workspaces | `1024 MiB` cho mỗi kho |
| RAM khả dụng tối thiểu trước khi chạy | `BUILD_MIN_FREE_RAM_MB=350` |

Profile không đổi giới hạn upload ZIP **20 MB** và tổng dự án qua CAS **300 MB**, cũng không đổi cấu hình mạng hoặc chống spam đã có. Hàng đợi đầy, thiếu tài nguyên hoặc vượt thời gian vẫn có thể khiến một yêu cầu bị từ chối/thất bại.

## Kiểm tra trên VPS

Các lệnh sau chỉ đọc thông tin:

```bash
free -h
nproc
df -h
sudo docker system df
sudo systemctl status 3012-build --no-pager
curl -fsS http://127.0.0.1:8787/v1/health
sudo journalctl -u 3012-build -n 100 --no-pager
```

Nếu đã tùy chỉnh `BUILD_PORT`, thay `8787` trong lệnh health bằng cổng thực tế. Health thành công xác nhận API đang phản hồi; hãy build thử mẫu `samples/HelloTweak` và một dự án người dùng thường dùng để kiểm tra compiler, SDK, thời gian, RAM và tải kết quả.

Theo dõi RAM khả dụng và đĩa khi thử nhiều yêu cầu liên tiếp. Nếu log báo container bị **OOM** hoặc vượt giới hạn RAM, dự án đó không vừa mức `1g`; không tự tăng RAM mỗi container hay số build đồng thời trên máy 2 GB trước khi đo phần RAM còn lại cho hệ điều hành, Docker và relay. Mã thoát `137` riêng lẻ chưa đủ để kết luận OOM vì tiến trình cũng có thể bị dừng theo cách khác.

## Giới hạn cần tính đến

- **300 MB mã nguồn không phải 300 MB RAM biên dịch.** C++ template, header lớn, nhiều kiến trúc và bước link có thể vượt 1 GiB ngay cả khi upload nhỏ. `make -j1` giảm tranh chấp tài nguyên nhưng không bảo đảm mọi dự án đều build được.
- **30 GB là tổng dung lượng ổ đĩa.** Ubuntu, Docker image, LLVM, iOS SDK, layer trung gian, file tải tạm và kết quả build cùng sử dụng đĩa. Bộ cài yêu cầu ít nhất **8 GiB trống** tại Docker Root Dir trước khi build/rebuild image đầy đủ; đây là ngưỡng dự phòng bảo thủ, chưa phải dung lượng image được đo hay bảo đảm luôn đủ.
- **Cache LRU không phải quota cứng.** Mục tiêu CAS/workspaces mỗi kho 1 GiB có thể bị vượt tạm thời bởi dữ liệu đang dùng và quá trình build; Docker và artifacts còn chiếm dung lượng riêng. Kiểm tra `df -h` cùng `docker system df` định kỳ khi vận hành.
- Giữ API bind ở `127.0.0.1` và giữ đường hầm **Cloudflare/domain hiện tại** trỏ tới đúng cổng dịch vụ. Profile tài nguyên không tự chuyển DNS hoặc đường hầm sang VPS mới. Khi vẫn dùng cùng URL API, thay đổi phía server này không yêu cầu build lại app iOS.
