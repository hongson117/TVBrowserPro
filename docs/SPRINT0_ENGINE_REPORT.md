# Sprint 0 — Báo Cáo Khảo Sát & Chọn Engine cho TV Browser Pro (tvOS)

## 1. Kết quả kiểm tra thực tế các dự án tvOS Browser & Engine (12/2026)

| Ứng viên | Nguồn đã kiểm tra | Cơ chế Engine thực tế | Ưu điểm | Hạn chế / Rủi ro | Kết luận |
|---|---|---|---|---|---|
| **Private WebKit (`WKWebView` động qua `dlopen`)** | `fdm96/Orbrisa` (cập nhật 11/2026), `jacknjill1689/appletv-nebula-browser` (11/2026), `jvanakker/tvOSBrowser` (12/2026), `timi2506/tvOS-Browser` (11/2026) | Nạp động `/System/Library/Frameworks/WebKit.framework/WebKit` lúc runtime + `objc_msgSend` (`WKWebView`, `WKWebViewConfiguration`, `WKWebsiteDataStore`, `WKUserContentController`) | Build sạch bằng `xcodebuild -sdk appletvos` chuẩn không cần vá SDK Xcode; gói `.ipa` nhỏ (~3–5 MB); hỗ trợ HTML5/CSS3/ES2024/WebGL/MSE/HLS; lưu cookie & đăng nhập bền vững; bàn giao mượt sang `AVPlayerViewController` | Cần vá runtime `WebCoreNSURLSessionTaskTransactionMetrics` (`_privacyStance`/`privacyStance`) cho tvOS mới; chỉ phát hành dạng Sideload (không lên App Store) | **CHỌN LÀM ENGINE CHÍNH V1.0** |
| **Local Chromium / Blink tvOS** | Upstream `chromium/src` (`target_os="ios" target_platform="tvos" use_blink=true`) | Chỉ mới hỗ trợ target `content_shell`, chạy bắt buộc ở chế độ **single-process** (tvOS không có BrowserEngineKit) | Engine Blink tương đồng Chrome desktop | Checkout >50 GB, thời gian build nhiều giờ (vượt giới hạn runner CI chuẩn), binary rất nặng (>100 MB), chưa có consumer shell hoàn chỉnh trên tvOS, áp lực RAM lớn | **Để ngỏ qua `BrowserEngineAdapter`, chưa dùng cho v1.0** |
| **Remote Chromium LAN** | Kiến trúc stream từ máy chủ LAN | Trình duyệt chạy trên PC/Server LAN rồi truyền khung hình sang TV | Tương thích gần 100% web desktop | Bắt buộc có máy chủ LAN bật liên tục, trái mục tiêu v1.0 "không cần cấu hình máy chủ" | **Không đưa vào v1.0 (module mở rộng sau nếu cần)** |

## 2. Các kỹ thuật sống còn trên phần cứng Apple TV thật (tvOS 17–26) đã tích hợp sẵn

1. **Không link tĩnh `WebKit.framework`**: `appletvos` SDK công khai không có header/tbd của WebKit. `TVBPWebKitView.m` nạp động qua `dlopen` với 3 đường dẫn fallback (`/System/Library/Frameworks/WebKit.framework/WebKit`, `PrivateFrameworks`, `StagedFrameworks`).
2. **Crash Shim `privacyStance` (`TVBPWebKitCrashShims.m`)**: Tự động đăng ký selector `_privacyStance` và `privacyStance` trên `WebCoreNSURLSessionTaskTransactionMetrics` lúc `+load` để tránh crash `unrecognized selector` trên các bản tvOS mới.
3. **Bất đồng bộ 100% khi gọi JavaScript**: Không xoay vòng run-loop đồng bộ trong `evaluateJavaScript` để tránh lỗi tvOS giới hạn event nesting (>4 tầng).
4. **An toàn vòng đời delegate**:
   - `TVBPWeakScriptMessageForwarder` + `class_addProtocol(..., WKScriptMessageHandler)` phá vỡ retain cycle của `WKUserContentController`.
   - `TVBPCompletionGuard` bảo đảm completion handler của `alert`/`confirm`/`prompt` luôn được gọi đúng 1 lần dù người dùng thoát bằng nút Menu.
5. **Bật cờ media hiện đại trên `WKPreferences`**: Tự kiểm tra `respondsToSelector:` rồi bật `_setMediaSourceEnabled:`, `_setManagedMediaSourceEnabled:`, `_setMediaCapabilityGrantsEnabled:`, `setElementFullscreenEnabled:` và ghi lại danh sách cờ đã bật vào endpoint `/health` của cổng Log `:8090`.
6. **Quy tắc Single-Decoder cho Video**: Khi chuyển luồng HLS/MP4 sang `AVPlayerViewController`, JS khóa tạm dừng thẻ `<video>` trên trang web (`window.__tvbpNativeVideoLock = true`) và truyền kèm `User-Agent`, `Referer`, `Origin` cùng toàn bộ cookie từ `WKHTTPCookieStore`. Khi bấm Menu thoát player, video web tự nối lại tại đúng thời điểm đang xem.

## 3. Kiến trúc Adapter mở rộng

`BrowserEngineAdapter` (Swift protocol tại `Sources/Engine/BrowserEngineAdapter.swift`) tách hoàn toàn UI SwiftUI, Tab Manager, Bookmark/History, Cursor Mode, và iPhone Remote khỏi WebKit. Khi cần thử nghiệm Blink local hoặc Remote Chromium LAN về sau, chỉ cần thêm một adapter mới tuân theo protocol này.

## 4. Ma trận nghiệm thu trên Apple TV Gen 7 (Apple TV 4K 3rd Gen)

| Hạng mục | Kịch bản kiểm thử | Trạng thái |
|---|---|---|
| Cổng Log `:8090` | Mở `http://<ip-tv>:8090/` và chạy `.\scripts\tail-tv-logs.ps1 -AppleTVIP <ip-tv>` đọc được `BOOT`, `WEBKIT`, `JS`, `VIDEO`, `/health`, `/crash` | Chưa kiểm chứng trên máy thật (cần sideload IPA) |
| Google | Gõ từ khóa từ Home/Omnibox & iPhone Remote, tải trang kết quả, click link bằng Cursor Mode | Chưa kiểm chứng trên máy thật |
| YouTube | Mở `youtube.com`, phát HTML5 video, phóng fullscreen (HTML5 hoặc AVPlayer), tua ±10s | Chưa kiểm chứng trên máy thật |
| Facebook | Đăng nhập (nhập bằng iPhone Keyboard `:8080`), cuộn News Feed, giữ session sau khi mở lại app | Chưa kiểm chứng trên máy thật |
| Gmail | Mở `mail.google.com`, đăng nhập, nhập nội dung ô soạn thư qua iPhone Keyboard | Chưa kiểm chứng trên máy thật |
| GitHub | Mở `github.com`, duyệt repo, đọc mã nguồn, mở link sang tab mới | Chưa kiểm chứng trên máy thật |
| Website phim (HTML5/HLS) | Bắt link `.m3u8`/`.mp4`, phát trong `AVPlayerViewController`, hiện phụ đề WebVTT, tua mượt bằng Siri Remote | Chưa kiểm chứng trên máy thật |
| Trang tin tức | Mở `vnexpress.net`, đọc bài, cuộn trang, bật/tắt Ad Blocker | Chưa kiểm chứng trên máy thật |
