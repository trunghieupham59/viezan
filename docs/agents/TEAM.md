# Đội phát triển Viezan

Tài liệu này mô tả ai làm gì khi nhiều AI agent cùng phát triển Viezan. Luật
sản phẩm và an toàn vẫn nằm ở [`AGENTS.md`](../../AGENTS.md); purpose agent,
workflow, skill và rule nằm ở [`agent/`](./agent/README.md). Tài liệu này chỉ
thêm phần tổ chức: phòng ban, quyền quyết định và luồng bàn giao.

## Phòng ban

| Phòng ban | Thành viên | Phụ trách | Không làm |
|---|---|---|---|
| Product | Người dùng (Product Owner), Claude (PM) | PO chốt ưu tiên, nghiệm thu, quyết định merge và release. PM cắt story, viết tiêu chí nghiệm thu, giữ bảng sprint, viết brief cho các agent. | PM không tự đổi ưu tiên hay phạm vi đã chốt với PO. |
| Engineering | Codex (dev chính), Claude (dev) | Codex hiện thực story trong `apps/macos`, `apps/desktop-qt`, `native/`, `contracts/`, `crates/`. Claude sửa nhỏ sau review và nhận story song song ở vùng file khác. | Hai dev không sửa cùng một vùng file trong cùng một lúc. |
| Infra / DevOps | Codex | `scripts/native/`, `.github/workflows/`, đóng gói, ký, cập nhật, phiên bản và changelog. | Không publish, không đẩy tag, không chạm khoá ký khi PO chưa yêu cầu. |
| QA | Claude, PO | Claude đọc diff, chạy lại build và test ngoài sandbox, đối chiếu tiêu chí nghiệm thu, chạy release readiness. PO duyệt UI bằng tay trên app thật. | Claude không tự mở app để QA giao diện khi PO chưa yêu cầu. |
| Design + review độc lập | Antigravity (`agy`) | Viết design spec trước story có UI, review diff độc lập sau khi hiện thực. Chỉ đọc. | Không sửa file, không chạy lệnh shell. |

## Quyền quyết định

| Việc | Quyết định | Thực hiện | Kiểm tra |
|---|---|---|---|
| Ưu tiên, phạm vi, nghiệm thu | PO | PM | — |
| Cắt story, tiêu chí nghiệm thu | PM | PM | PO |
| Thiết kế UI và copy | PO | Antigravity | PM |
| Code tính năng, sửa lỗi | PM | Codex hoặc Claude | QA + Antigravity |
| CI, đóng gói, release | PO | Codex | QA |
| Commit, push, merge, publish | PO | Agent được PO giao | — |

## Luồng một story

1. **PM** viết story: mục tiêu, vùng file, tiêu chí nghiệm thu, lệnh kiểm tra.
2. **Design** (chỉ khi có UI): Antigravity trả spec trước khi viết code UI.
3. **Dev** hiện thực đúng phạm vi story, kèm test, và ghi báo cáo vào
   `docs/migration/native-implementation/` khi story thuộc migration, hoặc vào
   `docs/migration/rust-core/` khi story thuộc
   [backlog Rust core](../plans/rust-core-backlog.md).
4. **QA** đọc diff, chạy lại test của vùng bị ảnh hưởng ngoài sandbox và ghi
   kết quả thật vào báo cáo.
5. **Review độc lập**: Antigravity review diff; PM áp các sửa nhỏ.
6. **PO** duyệt UI bằng tay nếu có, rồi quyết định commit và merge.

## Nhịp làm việc

- Story nhỏ, mỗi story một lát tính năng; chuyển lần lượt qua các vai thay vì
  giao từng agent một lô lớn.
- Không để agent ngồi chờ: Design đi trước một story, phần logic không phụ
  thuộc thiết kế bắt đầu ngay, mỗi agent có việc kế tiếp xếp sẵn.
- Một checkout, không dùng worktree. Tách luồng song song theo thư mục
  (`apps/macos/**` và `apps/desktop-qt/**`).
- Test theo bộ lọc cho từng story, chạy đủ bộ một lần cuối sprint.
- Trước khi kết luận một sprint, liệt kê file đã đổi và tách riêng thay đổi
  không thuộc sprint; không hoàn tác chúng.
- Báo cáo tách riêng: mã nguồn, test, build và nghiệm thu trên app thật, kể cả
  phần chưa chạy và lý do.
