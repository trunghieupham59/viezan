# Bản ghi quyết định kiến trúc (ADR)

Mỗi ADR ghi lại một quyết định kiến trúc: bối cảnh, lựa chọn, lý do và hệ quả.
Khi phần lớn mã do AI viết, ADR là nơi agent tra cứu "vì sao làm thế này" thay
vì mở lại một quyết định đã chốt ở mỗi phiên làm việc.

## Danh sách

| Số | Tiêu đề | Trạng thái | Ngày |
|---|---|---|---|
| [0001](0001-rust-shared-core.md) | Lõi logic dùng chung viết bằng Rust | Chấp nhận, có cổng thoát | 2026-12-19 |
| [0002](0002-windows-linux-ui.md) | Lớp UI trên Windows và Linux | Đề xuất | 2026-12-19 |

## Khi nào viết ADR

Viết trước khi viết mã, khi thay đổi thuộc một trong các loại:

- Thêm hoặc bỏ ngôn ngữ, framework, runtime, công cụ build.
- Đổi ranh giới giữa các lớp (UI, core, helper đặc quyền).
- Đổi định dạng dữ liệu lưu trên đĩa hoặc cách lưu bí mật.
- Đảo ngược một ADR đã chấp nhận.

Sửa lỗi, tính năng trong kiến trúc hiện có và refactor cục bộ không cần ADR.

## Quy ước

- Tên file: `NNNN-ten-ngan.md`, số tăng dần, không dùng lại số.
- Trạng thái: `Đề xuất`, `Chấp nhận`, `Bác bỏ`, `Thay thế bởi NNNN`.
- PO là người chuyển trạng thái sang `Chấp nhận` hoặc `Bác bỏ`.
- ADR đã chấp nhận không sửa nội dung quyết định. Muốn đổi thì viết ADR mới và
  đánh dấu bản cũ là đã bị thay thế.
- Cập nhật bảng ở trên trong cùng thay đổi.

## Mẫu

```markdown
# ADR-NNNN: Tiêu đề

Trạng thái: Đề xuất. Ngày: YYYY-MM-DD. Người quyết: PO.

## Bối cảnh

Vấn đề đang gặp và các ràng buộc.

## Quyết định

Chọn gì, viết ở thể khẳng định.

## Phương án đã cân nhắc

Từng phương án, điểm được và điểm mất.

## Hệ quả

Việc phải làm, thứ phải chấp nhận, tài liệu phải sửa.

## Cổng xem lại

Điều kiện nào khiến quyết định này được xem lại, và ai xem.
```
