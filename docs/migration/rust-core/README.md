# Rust core: bắt đầu ở đây

Agent mở phiên mới để làm việc về lõi Rust thì đọc file này trước. Nó chỉ nói
cách bắt nhịp; nội dung nằm ở [kế hoạch](../../plans/rust-core.md),
[backlog](../../plans/rust-core-backlog.md),
[hợp đồng FFI](../../plans/rust-core-ffi.md) và [ADR](../../adr/README.md).

## Bắt nhịp trong năm bước

1. Chạy `npm run check:rust-env`. Lệnh này chỉ đọc phiên bản công cụ, không cài
   gì. Thiếu công cụ bắt buộc thì dừng và báo PO.
2. Mở [backlog](../../plans/rust-core-backlog.md). Story kế tiếp là dòng đầu
   tiên có trạng thái `Chưa làm` mà mọi phụ thuộc đã `Xong`. Dòng `Chờ PO` thì
   hỏi PO, không tự làm thay.
3. Đọc phần chi tiết của story đó, rồi mục 6 của kế hoạch. Story chạm ranh giới
   core và UI thì đọc thêm hợp đồng FFI.
4. Chạy `git status`. Checkout này thường có thay đổi dở của phiên khác. Không
   hoàn tác, không stash, không gộp chúng vào story; ghi riêng trong báo cáo.
5. Làm theo skill [`viezan-rust-core`](../../agents/skill/viezan-rust-core/SKILL.md)
   và ghi báo cáo theo [mẫu](TEMPLATE.md).

Prompt ngắn nhất để bắt đầu một phiên:

```text
Tiếp tục Rust core.
```

Gặp prompt này, agent làm đủ năm bước trên rồi nói story nào sẽ làm, vùng file
nào sẽ chạm và lệnh nào sẽ chạy, trước khi sửa file đầu tiên.

## Một story đi qua những ai

Theo [`TEAM.md`](../../agents/TEAM.md):

| Bước | Vai | Việc |
|---|---|---|
| 1 | PM (Claude) | Chọn story, viết brief từ backlog, chạy `cargo fetch` ngoài sandbox nếu story thêm crate đã được duyệt |
| 2 | Dev (Codex) | Hiện thực đúng vùng file của story, kèm test |
| 3 | QA (Claude) | Đọc diff, chạy lại lệnh kiểm tra ngoài sandbox, ghi kết quả thật vào báo cáo |
| 4 | Review độc lập (Antigravity) | Đọc diff theo danh sách file được nêu tên, không chạy lệnh |
| 5 | PO | Duyệt, quyết định commit và merge |

Prompt mẫu cho từng vai nằm ở
[README của agent `rust-core`](../../agents/agent/rust-core/README.md).

## Ràng buộc môi trường

- **Một checkout, không worktree.** Cargo build vào `.native-build/cargo`, dùng
  chung cho mọi phiên, để không sinh thêm thư mục build. Story RC-02 cấu hình
  việc này trong `.cargo/config.toml`.
- **Sandbox của Codex không có mạng** (`.codex/config.toml`). Cargo không tải
  được crate trong đó. Khi story thêm crate, PM tải trước ngoài sandbox, Codex
  build với `--offline`. RC-02 phải chứng minh cách này chạy được và sửa mục này
  theo kết quả.
- **Không cài toolchain hay crate khi PO chưa đồng ý.** Các lệnh `cargo install`,
  `add`, `remove`, `update`, `publish` đều hỏi trước, theo `.claude/settings.json`
  và `.codex/rules/viezan.rules`.
- **Phiên bản Rust** được ghim trong `rust-toolchain.toml` từ RC-02. Trước đó
  dùng bản stable đang cài trên máy.

## Việc đang chờ PO

| Việc | Cần cho | Ghi chú |
|---|---|---|
| Merge PR chứa các tài liệu này | Mọi story | Hoàn tất RC-00 |
| Duyệt danh sách crate ở bảng dưới | RC-11, RC-12, RC-13 | Duyệt trước thì ba story này không phải dừng chờ |
| Ngưỡng chấp nhận cho số đo | RC-15 | Chốt khi có số đo thật |

Crate đề xuất cho Giai đoạn 1. Phiên bản, giấy phép và tình trạng bảo trì được
xác minh và ghi vào báo cáo của story lúc thêm.

| Crate | Dùng cho | Story |
|---|---|---|
| Một crate xác minh Ed25519 (ứng viên: `ed25519-dalek`) | Xác minh chữ ký bản cập nhật | RC-11 |
| `base64` | Giải mã khoá và chữ ký | RC-11 |
| `serde`, `serde_json` | Đọc fixture trong test | RC-11 |
| `uniffi` | Sinh binding Swift | RC-12 |
| `cxx` | Cầu nối C++ | RC-13 |

## Báo cáo

Mỗi story một file `RC-NN.md` trong thư mục này, theo [mẫu](TEMPLATE.md). Thêm
một dòng vào danh sách dưới đây khi ghi báo cáo.

Chưa có báo cáo nào.
