# Zenix Ops — quản lý server Linux từ điện thoại

Hai phần:

| Thư mục | Nội dung |
|---|---|
| `agent/` | `zenix-agent`, 1 binary Go không phụ thuộc thư viện ngoài, chạy trên server bằng systemd, nghe ở `127.0.0.1:18600` |
| `app/` | App Flutter (Android + iOS), tiếng Việt |
| `deploy/` | systemd unit, config mẫu, script cài, mẫu vhost OpenLiteSpeed |

## Theo dõi

- **Tổng quan**: CPU (và load), RAM, swap, ổ đĩa, mạng, uptime; lịch sử 1h/6h/24h (agent giữ 24h, mẫu 10 giây).
- **Container**: trạng thái, health, CPU/RAM từng container (làm mới 30 giây), tìm kiếm, lọc container có vấn đề, xem log.
- **Dịch vụ systemd** trong danh sách cấu hình: trạng thái, RAM, log journald.
- **Công cụ**: top tiến trình theo CPU/RAM, dung lượng Docker có thể dọn, ngày hết hạn chứng chỉ Let's Encrypt, jail fail2ban và IP bị chặn, nhật ký thao tác.

## Cảnh báo và cách xử lý

Agent tự đánh giá và trả về cảnh báo kèm nút xử lý:

| Cảnh báo | Điều kiện mặc định | Nút xử lý |
|---|---|---|
| CPU cao | trung bình 5 phút ≥ 90% | (xem tiến trình) |
| Load cao | load5 / số core ≥ 1.5 | — |
| RAM sắp hết | ≥ 90% | Giải phóng page cache |
| Swap gần đầy | ≥ 80% | Làm trống swap (chỉ khi RAM trống đủ chứa + 2 GiB) |
| Ổ đĩa sắp đầy | ≥ 85% (nghiêm trọng ≥ 95%) | Dọn Docker, thu gọn journald |
| Container dừng / restart liên tục / unhealthy | thoát mã khác 0, `restarting`, `unhealthy` | Khởi động / khởi động lại |
| Dịch vụ không chạy | không `active` | Khởi động lại (nếu được phép) |
| Chứng chỉ sắp hết hạn | < 14 ngày | certbot renew |

Ngưỡng nằm trong `thresholds` của config. Container thoát mã 0 (kiểu `*-migrate`) không bị cảnh báo; bỏ qua thêm bằng `ignore_containers`, chứng chỉ không còn dùng bằng `ignore_certs`.

Có thể nhận cảnh báo qua **Telegram** (điền `telegram.bot_token` và `chat_id`): agent kiểm tra mỗi phút, gửi khi có cảnh báo mới, khi nâng lên mức nghiêm trọng và khi đã ổn lại.

## An toàn

- Không có lệnh shell tuỳ ý. Chỉ các thao tác cố định: start/stop/restart container, restart dịch vụ trong danh sách, `drop_caches`, `swap_reset`, `docker_prune` (image dangling + build cache, **không** đụng volume), `journal_vacuum`, `certbot_renew`, bỏ chặn IP fail2ban, SIGTERM một PID (không cho systemd/sshd/dockerd/containerd/journald).
- `docker`, `sshd`, `firewalld` mặc định **chỉ xem** (`restartable: false`) vì khởi động lại từ xa có thể dừng mọi container hoặc làm mất kết nối.
- Xác thực bằng Bearer token (32 byte ngẫu nhiên, so sánh hằng thời gian); sai 10 lần trong 15 phút thì IP bị khoá. Trong app, token lưu trong Keychain/Keystore.
- Mọi thao tác ghi vào `/var/lib/zenix-agent/audit.log` (ai, lúc nào, kết quả).
- Agent chỉ nghe localhost; ra ngoài qua HTTPS của LiteSpeed (`deploy/litespeed-vhost.conf`, chỉ chuyển `/api/`), hoặc chỉ qua WireGuard (wg-easy đã có trên server).

## Cài agent

```bash
./deploy/install.sh zenix-server        # build, copy, tạo token + config lần đầu, bật service
ssh zenix-server cat /etc/zenix-agent/token
```

Chạy lại script để cập nhật binary; config và token được giữ nguyên. Sửa config xong: `systemctl restart zenix-agent`.

Đưa ra HTTPS (ví dụ `ops.zenix.vn`): tạo bản ghi DNS, chép `deploy/litespeed-vhost.conf` thành vhost, khai báo vhost/listener trong `httpd_config.conf` như các vhost khác, cấp cert bằng certbot webroot, rồi `systemctl restart lshttpd`.

## API

Tất cả cần `Authorization: Bearer <token>`, trừ `/api/health`.

```
GET  /api/overview                 host + cảnh báo + số container + lịch sử 1h
GET  /api/history?minutes=360
GET  /api/containers               GET /api/containers/{name}/logs?tail=200
POST /api/containers/{name}/{start|stop|restart}
GET  /api/services                 GET /api/services/{name}/logs?lines=200
POST /api/services/{name}/restart
GET  /api/processes?sort=cpu|mem   GET /api/certs   GET /api/security   GET /api/docker/df
GET  /api/actions                  POST /api/actions/{id}  {"param": "..."}
GET  /api/jobs                     GET /api/jobs/{id}
```

Thao tác thay đổi trạng thái trả về `202` và một job; app hỏi `/api/jobs/{id}` tới khi xong.

## App

```bash
cd app
flutter run                       # thiết bị/emulator đang kết nối
flutter build apk --release       # Android (hiện ký bằng debug key, cần keystore riêng trước khi phát hành)
flutter build ipa                 # iOS, cần CocoaPods + tài khoản Apple Developer
```

Mở app → Thêm server → nhập địa chỉ (`https://ops.zenix.vn`) và token → Kiểm tra kết nối.
