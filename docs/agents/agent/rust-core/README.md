# Agent: rust-core

Dùng cho mọi story trong [backlog Rust core](../../../plans/rust-core-backlog.md)
và mọi thay đổi dưới `crates/`.

Đọc `rust-core.json`, resolve workflow `rust-core-migration`, rule `rust-core`
và skill `viezan-rust-core`. Điểm vào:
[kế hoạch](../../../plans/rust-core.md),
[hợp đồng FFI](../../../plans/rust-core-ffi.md),
[ADR](../../../adr/README.md).

Prompt mẫu:

```text
Dùng agent rust-core làm story RC-02 trong docs/plans/rust-core-backlog.md.
Chỉ sửa vùng file của story, chạy đúng lệnh kiểm tra của story và ghi báo cáo
docs/migration/rust-core/RC-02.md.
```

Không tự cắt story mới, không thêm crate, không đổi hành vi người dùng thấy,
không commit hay push khi PO chưa giao.
