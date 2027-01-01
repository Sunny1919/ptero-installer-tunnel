# pterodactyl-installer (Cloudflare Tunnel Edition)

Clone từ [pterodactyl-installer](https://github.com/pterodactyl-installer/pterodactyl-installer) (`v1.4.0`), được chỉnh sửa để cài **Pterodactyl Panel + Wings** qua **Cloudflare Tunnel (`cloudflared`)** dành cho VPS **không có IPv4 public** (IPv6-only / NAT / CGNAT).

---

## Chạy nhanh (One-liner)

Chạy bằng quyền `root` trên VPS:

```bash
bash <(curl -s https://raw.githubusercontent.com/Sunny1919/ptero-installer-tunnel/master/install.sh)
```

> **Lưu ý cho VPS IPv6-only:** Nếu VPS không truy cập được `raw.githubusercontent.com` qua IPv6, bạn có thể dùng DNS64/NAT64, Cloudflare WARP, hoặc tải repo về máy rồi upload lên VPS và chạy trực tiếp:
> ```bash
> bash install.sh
> ```
> Script tự phát hiện chạy **local** và không cần tải lại các file script từ GitHub.

---

## Tính năng mới so với bản gốc

- **Mặc định dùng `--protocol http2`** cho `cloudflared` (ổn định & nhanh hơn `quic` trên VPS NAT / tuyến quốc tế đường dài như NL ↔ VN), kèm tuỳ chọn đổi sang `quic` hoặc `auto`.
- **Tối ưu tốc độ sẵn:** tự bật & tinh chỉnh **PHP OPcache** và thêm header `Cache-Control: public, max-age=2592000, immutable` cho `/assets/` trong Nginx để Cloudflare Edge (`colo=SIN`, v.v.) cache file tĩnh tự động.
- **Upgrade Panel v1 → v2 an toàn:** mục `[3]` trong menu tự backup database (`.sql`), `.env`, thư mục v1 cũ, cài `php8.3-intl` (+ Node.js 22 nếu build từ `2.0-develop`), build v2 ở thư mục song song rồi mới swap, kèm lệnh rollback nếu cần.
- **Tối ưu hệ thống đã cài sẵn:** mục `[4]` trong menu tự chuyển `cloudflared` sang `http2` + bật OPcache + thêm cache `/assets/` cho Nginx mà không cần cài lại Panel.
- **Tự động phát hiện VPS không có IPv4** và mặc định cấu hình `--edge-ip-version 6` cho `cloudflared.service`.
- **Hỗ trợ 3 chế độ Cloudflare Tunnel:**
  1. **Dashboard Tunnel Token (khuyên dùng):** Dán token từ Cloudflare Zero Trust -> tự cài `cloudflared` và bật service systemd với `--edge-ip-version 6` (hoặc `auto`/`4`).
  2. **Local CLI Login:** Chạy `cloudflared tunnel login`, tạo tunnel, tự route DNS và ghi `/etc/cloudflared/config.yml` (giữ nguyên rule cũ khi cài cả Panel và Wings chung 1 VPS).
  3. **Manual:** Bỏ qua cài `cloudflared` (dùng tunnel có sẵn).
- **Nginx chỉ bind loopback (`127.0.0.1` / `[::1]`):** Không mở public port `80`/`443`, tự khôi phục IP thật qua `CF-Connecting-IP` và ép `HTTPS on` / `X-Forwarded-Proto: https`.
- **Tự cấu hình Laravel `.env`:** `APP_URL=https://<domain>` và `TRUSTED_PROXIES=*`.
- **Bỏ qua Let's Encrypt & check IPv4 (`checkip.pterodactyl-installer.se`)** khi bật Cloudflare Tunnel.
- **Tiện ích `ptero-wings-cf`:** Sau khi paste/auto-deploy `/etc/pterodactyl/config.yml` cho Wings, chạy `ptero-wings-cf 8080` để tự đặt `api.host: 127.0.0.1`, `api.port: 8080`, `api.ssl.enabled: false`, `api.trusted_proxies: [127.0.0.1, "::1"]` và restart Wings.
- **Hỗ trợ gỡ cài đặt** cả `cloudflared` service và `/etc/cloudflared` trong menu uninstall.

---

## Cấu hình Cloudflare Dashboard & Panel

### Panel (`panel.example.com`)
- **Cloudflare Zero Trust → Networks → Tunnels → Public Hostname:**
  - Domain: `panel.example.com`
  - Service: `HTTP` → `127.0.0.1:80` (hoặc port bạn chọn)
- **SSL/TLS mode:** chọn **Full** hoặc **Full (strict)** (không dùng Flexible).
- Không bật tường đăng nhập Cloudflare Access lên `/api/*` để Wings giao tiếp bình thường.

### Wings (`node.example.com`)
- **Trên Panel (Nodes → Create New):**
  - FQDN: `node.example.com`
  - Communicate Over SSL: **Use SSL Connection**
  - Behind Proxy: **Behind Proxy**
  - Daemon Port: **443**
- **Cloudflare Zero Trust → Public Hostname:**
  - Domain: `node.example.com`
  - Service: `HTTP` → `127.0.0.1:8080` (hoặc port bạn chọn)
- Sau khi tạo Node và paste `/etc/pterodactyl/config.yml` (hoặc chạy lệnh Auto Deploy), chạy:
  ```bash
  ptero-wings-cf 8080
  ```

---

## Lưu ý quan trọng

- **Cloudflare Tunnel (miễn phí)** chỉ tunnel **HTTP/HTTPS/WebSocket** (Panel web, Wings API, Console web, File Manager).
- **Port game server (TCP/UDP)** và **SFTP (`2022`)** không đi qua Cloudflare Tunnel HTTP miễn phí. Bạn cần dùng IPv6 trực tiếp hoặc relay TCP/UDP (ví dụ: Playit.gg, FRP, WireGuard qua VPS có IPv4).

---

## Giấy phép

Dựa trên [pterodactyl-installer](https://github.com/pterodactyl-installer/pterodactyl-installer), phát hành theo giấy phép **GPL v3** ([LICENSE](LICENSE)).
