# ADR-0002: Lớp UI trên Windows và Linux

Trạng thái: Đề xuất, chờ spike ở story RC-21 và RC-22. Ngày: 2026-12-19. Người
quyết: PO.

## Bối cảnh

Windows và Linux đang dùng Qt Quick/QML, khoảng 8.500 dòng QML trong
`apps/desktop-qt/qml`. Sau [ADR-0001](0001-rust-shared-core.md), logic sẽ nằm
trong `viezan-core`, nên lớp UI có thể thay mà không đụng tới logic.

PO muốn dùng Rust nhiều nhất có thể và muốn frontend nhỏ gọn, nhẹ và đẹp. Viezan
là app chat theo theme glass, nên chất lượng hiển thị markdown, code block và
hiệu ứng nền trong suốt là phần người dùng thấy rõ nhất.

macOS không nằm trong quyết định này. SwiftUI/AppKit giữ nguyên.

## Quyết định

Chưa quyết. Ứng viên được đề xuất là **Tauri**: backend Rust gọi thẳng
`viezan-core`, UI viết bằng HTML/CSS chạy trong WebView của hệ điều hành.

Quyết định được chốt sau khi spike chạy trên máy Windows và Linux thật và được
so với bản Qt hiện tại.

## Phương án đã cân nhắc

| Phương án | Được | Mất |
|---|---|---|
| Giữ Qt/QML | Không viết lại UI; đã qua các đợt nghiệm thu glass trên Windows | Vẫn cần C++ làm lớp nối; bộ cài mang theo runtime Qt |
| **Tauri** | Bộ cài nhỏ; markdown, code block và chọn văn bản có sẵn; dùng lại `resources/tokens.css`; không còn C++ | Viết lại toàn bộ UI; control là control web; Windows chạy WebView2 còn Linux chạy WebKitGTK nên phải kiểm thử hai engine |
| Slint | RAM thấp nhất; UI cũng viết bằng Rust | Tự xây phần hiển thị nội dung chat; hiệu ứng và rich text hạn chế hơn |

Điều đã kiểm tra trong tài liệu Tauri ngày 2026-12-19:

- Tauri dùng WebView2 trên Windows, WKWebView trên macOS và WebKitGTK trên Linux.
- Hiệu ứng cửa sổ (`setEffects`) có Mica, Acrylic và vibrancy. Mica chỉ có trên
  Windows 11. **Linux không được hỗ trợ**, nên glass trên Linux phải dựng hoàn
  toàn bằng CSS.
- Dữ liệu stream từ Rust sang frontend đi qua `Channel`.

Điều chưa kiểm tra và spike phải trả lời: IME tiếng Việt và tiếng Nhật trong
composer, trình đọc màn hình, RAM thật, độ mượt của blur trên WebKitGTK.

## Hệ quả nếu chọn Tauri

- Bản Qt đóng băng tính năng, chỉ nhận sửa lỗi, cho tới khi UI mới đạt ma trận
  nghiệm thu.
- Các luật trình bày trong `AGENTS.md` và `.claude/rules/ui-ux.md` phải sửa:
  "reuse native controls" không còn đúng cho Windows và Linux.
- `apps/desktop-qt`, `crates/viezan-ffi-qt` và phần Qt trong `scripts/native/`
  bị xoá ở giai đoạn dọn dẹp.
- Cần thêm hệ thống build và kiểm thử cho frontend web.

## Hệ quả nếu giữ Qt

- Các module tiếp tục được nối sang C++ qua `cxx` như ở RC-13.
- `spikes/tauri-chat/` bị xoá.

## Cổng xem lại

Story RC-22 trình PO, cho cả spike và bản Qt trên cùng máy: RAM lúc rảnh và với
200 tin nhắn, kích thước bộ cài, thời gian khởi động, cùng kết quả kiểm tay về
IME, trình đọc màn hình và glass. PO ghi quyết định vào mục dưới đây.

### Quyết định tại cổng RC-23

Chưa có.
