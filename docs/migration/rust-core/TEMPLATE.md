# RC-NN: tên story

Ngày: YYYY-MM-DD. Dev: … QA: … Review độc lập: …

Capability đã dùng: agent `rust-core`, workflow `rust-core-migration`, rule
`rust-core`, skill `viezan-rust-core`.

## Kết quả

Một hoặc hai câu: story đạt hay chưa, và còn thiếu gì.

## Tiêu chí nghiệm thu

| Tiêu chí (chép từ backlog) | Đạt | Bằng chứng |
|---|---|---|
| … | Có / Không | Lệnh, file hoặc dòng test |

## File đã đổi

- `đường/dẫn`: đổi gì.

Thay đổi của phiên khác có mặt trong checkout lúc làm (không thuộc story):

- Không có, hoặc liệt kê file.

## Kiểm tra

Ghi lệnh đã chạy thật và kết quả thật. Lệnh không chạy thì ghi `Không chạy` kèm
lý do.

| Lệnh | Nơi chạy | Kết quả |
|---|---|---|
| `cargo fmt --check` | macOS, ngoài sandbox | … |
| `cargo clippy -- -D warnings` | … | … |
| `cargo test` | … | … |
| `swift test --package-path apps/macos` | … | … |
| `ctest` (Windows) | CI | … |
| `ctest` (Linux) | CI | … |

Nghiệm thu trên app thật: `Không chạy`, hoặc ai kiểm, trên máy nào, thấy gì.

## Số đo

Chỉ khi story yêu cầu. Ghi cách đo.

## Phụ thuộc mới

| Crate | Phiên bản | Dùng để | Giấy phép | Tình trạng bảo trì | PO duyệt ngày |
|---|---|---|---|---|---|

## Hai bản cũ lệch nhau ở đâu

Không có, hoặc: đầu vào, kết quả bản Swift, kết quả bản C++, PO chọn bản nào.

## Rủi ro còn lại và story kế tiếp

- …
