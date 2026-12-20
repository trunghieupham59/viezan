# Agent: rust-core

Dùng cho mọi story trong [backlog Rust core](../../../plans/rust-core-backlog.md)
và mọi thay đổi dưới `crates/`.

Đọc `rust-core.json`, resolve workflow `rust-core-migration`, rule `rust-core`
và skill `viezan-rust-core`. Điểm vào:
[kế hoạch](../../../plans/rust-core.md),
[hợp đồng FFI](../../../plans/rust-core-ffi.md),
[ADR](../../../adr/README.md).

Phiên mới bắt đầu từ [điểm vào](../../../migration/rust-core/README.md).

## Prompt mẫu

Bắt nhịp, cho bất kỳ agent nào:

```text
Tiếp tục Rust core.
```

Dev (Codex), một story:

```text
Dùng agent rust-core làm story RC-02 trong docs/plans/rust-core-backlog.md.
Đọc docs/migration/rust-core/README.md trước. Chỉ sửa vùng file của story,
không chạm file phiên khác đang sửa, build cargo với --offline, chạy đúng lệnh
kiểm tra của story và ghi báo cáo docs/migration/rust-core/RC-02.md theo
TEMPLATE.md. Không commit, không push, không thêm crate.
```

QA (Claude), sau khi dev xong:

```text
QA story RC-02 của Rust core. Đọc diff, đối chiếu từng tiêu chí nghiệm thu trong
backlog, chạy lại lệnh kiểm tra ngoài sandbox và sửa mục Kiểm tra của báo cáo
theo kết quả thật. Liệt kê riêng file do phiên khác thay đổi.
```

Review độc lập (Antigravity), mỗi lần một câu hỏi và danh sách file nêu tên:

```text
KHÔNG chạy lệnh shell. Chỉ đọc các file sau: <danh sách file của story>.
Diff: <dán diff>. Câu hỏi: diff này có vi phạm luật nào trong
docs/agents/rule/rust-core/rules.json hoặc docs/plans/rust-core-ffi.md không?
Trả lời tối đa 300 từ, nêu file và dòng.
```

Không tự cắt story mới, không thêm crate, không đổi hành vi người dùng thấy,
không commit hay push khi PO chưa giao.
