# ADR-0001: Lõi logic dùng chung viết bằng Rust

Trạng thái: Chấp nhận, có cổng thoát ở story RC-15. Ngày: 2026-12-19. Người
quyết: PO.

## Bối cảnh

Viezan có hai bản logic nghiệp vụ. Bản Swift trong
`apps/macos/Sources/ViezanDomain` khoảng 7.400 dòng, bản C++ trong
`apps/desktop-qt` khoảng 8.400 dòng. Hai bản chỉ dùng chung tài nguyên và
fixture ở `contracts/native-workbench`. Mỗi tính năng và mỗi lần sửa lỗi phải
làm hai lần, và hai bản lệch nhau theo thời gian.

[Kiến trúc migration](../migration/architecture.md) từ tháng 10/2026 đã ghi
"Lõi: Rust library sau spike" như một ứng viên chưa quyết. Spike đó chưa từng
được chạy.

Phần lớn mã của dự án do AI agent viết, PO review. Số bản logic phải review
càng ít thì chất lượng càng dễ giữ.

## Quyết định

Gộp logic nghiệp vụ thành một thư viện Rust `crates/viezan-core`, nhúng vào app
trên cả ba hệ điều hành và chạy cùng tiến trình với UI.

- Swift gọi core qua UniFFI.
- C++ gọi core qua `cxx`, chừng nào còn dùng Qt.
- UI, tích hợp hệ điều hành và các helper đặc quyền ở lại phía native.
- Chuyển từng module theo [kế hoạch](../plans/rust-core.md), ranh giới theo
  [hợp đồng FFI](../plans/rust-core-ffi.md).

## Phương án đã cân nhắc

| Phương án | Được | Mất |
|---|---|---|
| Giữ hai bản như hiện tại | Không tốn công chuyển | Tiếp tục viết và sửa mọi thứ hai lần |
| Core bằng C++ dùng chung cho cả Swift | Không thêm ngôn ngữ | Swift gọi C++ phải qua lớp C hoặc interop còn hạn chế; không có lợi ích an toàn bộ nhớ |
| Core bằng Swift dùng chung cho cả Qt | Giữ nguyên phía macOS | Swift trên Windows và Linux, cùng việc gọi từ C++, là đường ít người đi |
| Sidecar riêng nói chuyện qua IPC | Ranh giới tiến trình rõ | Thêm tiến trình, thêm giao thức, thêm chế độ lỗi; kiến trúc migration đã dặn không mặc định chọn |
| **Core bằng Rust nhúng trong app** | Một bản logic, công cụ sinh binding cho cả Swift và C++, dùng được cho UI mới ở ADR-0002 | Thêm một ngôn ngữ và một toolchain, build phức tạp hơn, ranh giới async phải thiết kế kỹ |

## Hệ quả

- Repo có thêm workspace Cargo, `Cargo.lock` và ba lệnh cargo trong CI.
- Cần bộ luật cho agent ở `docs/agents/rule/rust-core/rules.json` và agent
  `rust-core`.
- Trong lúc chuyển, một số module chạy bằng core còn số khác chạy bằng bản cũ.
  Một module chỉ tính là xong khi bản cũ của nó đã bị xoá.
- Khi kế hoạch xong, `docs/migration/architecture.md`, README và CONTRIBUTING
  phải mô tả kiến trúc mới.

## Cổng xem lại

Story RC-15 trình PO số đo của Giai đoạn 1: kích thước app, thời gian build và
test, và các vấn đề gặp ở ranh giới stream và huỷ. PO ghi quyết định vào mục
dưới đây. Nếu dừng, xoá `crates/` và hai cầu nối, giữ lại các fixture mới.

### Quyết định tại cổng RC-15

Chưa có.
