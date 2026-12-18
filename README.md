# TV Browser Pro (tvOS — Apple TV)

Trình duyệt web tối ưu cho màn hình lớn Apple TV (tập trung Apple TV Gen 7 / 4K), gọn nhẹ, render nội bộ bằng **Local WebKit (`WKWebView` runtime)** qua lớp `BrowserEngineAdapter`, kèm **Con trỏ chuột Siri Remote**, **Multi-tab / Bookmark / History**, **Video HTML5 + Native `AVPlayer` Fullscreen (kèm phụ đề WebVTT)**, **iPhone Companion Remote (`:8080`)** và **Cổng Log chẩn đoán trực tiếp (`:8090`)**.

## Kiến trúc thư mục

- `Packages/TVBrowserCore/` — Swift Package thuần (biên dịch & chạy `swift test` độc lập cả trên Windows và macOS): `URLResolver`, `AdBlockEngine`, `BrowserModels`, `PersistenceStore`, `CursorPhysics`, `LogRingBuffer`, `HTTPProtocol` (HTTP/1.1 + SSE + RFC 6455 WebSocket), `WebVTTParser`, `MediaStreamClassifier`.
- `Sources/Engine/` — Cầu nối `WKWebView` động (`ObjC/TVBPWebKitView.h/.m`), bản vá crash tvOS (`ObjC/TVBPWebKitCrashShims.h/.m`), `TVBPInjectedScripts.swift`, và `BrowserEngineAdapter.swift`.
- `Sources/Services/` — `TVBPLogger.swift`, **Cổng Log `:8090`** (`DiagnosticLogServer.swift`), và **iPhone Companion `:8080`** (`iPhoneRemoteServer.swift` + `iPhoneRemoteWebUI.swift`).
- `Sources/State/BrowserStore.swift` — Quản lý Tab (tối đa 12 tab sống đồng thời), Session restore, Bookmark, History, Cursor/Scroll, Video Handover.
- `Sources/Video/NativeVideoPlayerView.swift` — `AVPlayerViewController` kèm Referer/UA/Cookies và hiển thị phụ đề WebVTT.
- `Sources/UI/` — `HomeScreenView`, `BrowserScreenView`, `CursorAndRemoteLayer`, `BrowserModalsView`, `ColorHex+QRCode`.
- `project.yml` & `.github/workflows/build-ipa.yml` — Sinh project XcodeGen và đóng gói `TVBrowserPro.ipa` tự động trên macOS CI.
- `scripts/tail-tv-logs.ps1` — Script Windows PowerShell theo dõi trực tiếp log từ Apple TV qua mạng LAN.

## Cổng Log trực tiếp trên Apple TV (`:8090`)

Cổng log được khởi động **đầu tiên ngay khi mở app** (trước cả WebKit và UI) để luôn đọc được lỗi khi build/test trên Apple TV:

- **Web Console trực tiếp:** `http://<IP-Apple-TV>:8090/` (tự stream SSE, lọc `ERROR/WARN/INFO/DEBUG`, lọc theo nhóm `BOOT/WEBKIT/NAV/JS/VIDEO/INPUT/REMOTE`, xem RAM/WebKit/Crash).
- **Stream trên terminal Windows/Mac:**
  ```powershell
  .\scripts\tail-tv-logs.ps1 -AppleTVIP 192.168.1.50
  ```
- **Xem nhanh tình trạng runtime (`/health`) hoặc Crash phiên trước (`/crash`):**
  ```powershell
  .\scripts\tail-tv-logs.ps1 -AppleTVIP 192.168.1.50 -Mode health
  .\scripts\tail-tv-logs.ps1 -AppleTVIP 192.168.1.50 -Mode crash
  .\scripts\tail-tv-logs.ps1 -AppleTVIP 192.168.1.50 -Mode snapshot -Level ERROR
  ```
- Địa chỉ IP và mã QR của cổng Log luôn hiển thị sẵn ngay trên **Home Screen** (`Log :8090`) và trong mục **Cài đặt → Mở Cổng Log**.

## iPhone Companion Remote (`:8080`)

Không cần cài app trên iPhone: quét mã QR trên màn hình Apple TV hoặc mở `http://<IP-Apple-TV>:8080` bằng Safari trên iPhone để:
- Gõ URL / tìm kiếm Google (mở tab hiện tại hoặc tab mới).
- Gõ tiếng Việt/Anh trực tiếp vào mọi ô `<input>`/`<textarea>` đang chọn trên TV (Google, Facebook, Gmail, GitHub).
- Di chuyển con trỏ chuột trên TV bằng Trackpad WebSocket độ trễ thấp, chạm để click, chạm đúp để mở Video Fullscreen.
- Chuyển tab, đóng tab, mở nhanh Bookmarks.

## Phím tắt Siri Remote

- **Phím mũi tên Lên / Xuống / Trái / Phải (Smart D-Pad mặc định)**: Nhảy trực tiếp kèm khung viền sáng xanh vào nút/link/ô nhập gần nhất và tự động cuộn trang khi chạm mép dưới/trên. Giữ phím mũi tên để di chuột hoặc cuộn liên tục.
- **Vuốt mặt cảm ứng**: Di chuyển con trỏ chuột tự do mượt (có vùng chết 14pt chống rung ngón tay khi bấm Select) và tự cuộn khi chạm mép màn hình.
- **Bấm Select**: Luôn nhấn trực tiếp vào nút/link đang được chọn trên trang web (không bị nhảy lên thanh công cụ ngay cả khi nhấp đúp).
- **Bấm Play/Pause**: Mở/đóng **Thanh công cụ** (URL, Lùi/Tiến, Tải lại, Đổi chế độ `Smart D-Pad / Chuột tự do / Cuộn trang`, Video Fullscreen, Bookmark, Tabs, Cài đặt). Khi đang ở Thanh công cụ, bấm **Mũi tên Xuống**, **Menu**, hoặc **Play/Pause** để quay lại trang web ngay.
- **Giữ Play/Pause (~0.5s)**: Đẩy video đang phát sang **Native Fullscreen Video Mode** (`AVPlayer` nếu bắt được HLS/MP4, hoặc phóng toàn màn hình HTML5 nếu là luồng blob/MSE).
- **Bấm Menu**: Đóng popup / đóng Thanh công cụ / thoát Video Fullscreen / quay lại trang trước.

## Build & Sideload IPA

### 1. Chạy Unit Test gói lõi (trên Windows hoặc macOS)
```powershell
cd Packages/TVBrowserCore
swift test
```

### 2. Build IPA trên macOS (hoặc tự động qua GitHub Actions `.github/workflows/build-ipa.yml`)
```bash
./scripts/build-ipa.sh
```
File đầu ra: `build/TVBrowserPro.ipa` (unsigned, sẵn sàng cài lên Apple TV Gen 7 bằng **Sideloadly**, **AltStore**, hoặc ký bằng Xcode).

## Cập nhật bản mới từ GitHub Releases

- App tự kiểm tra bản phát hành mới từ `https://api.github.com/repos/hongson117/TVBrowserPro/releases/latest` khi khởi động (và cho phép kiểm tra thủ công tại nút **Update** trên Home Screen hoặc **Cài đặt → Cập nhật từ GitHub**).
- Khi có bản mới, TV hiển thị mã QR tải thẳng tệp `TVBrowserPro.ipa` mới nhất, đồng thời giao diện **iPhone Remote (`:8080`)** hiện nút tải trực tiếp.
- Trên máy Windows, chạy nhanh lệnh sau để tải bản `.ipa` mới nhất về:
  ```powershell
  .\scripts\download-latest-ipa.ps1
  ```
