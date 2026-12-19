# Khôi phục cập nhật trong ứng dụng cho macOS Preview 2.6.2

## Thay đổi

| File | Thay đổi |
| --- | --- |
| `scripts/native/package_macos_preview.py` | Tạo và xác minh một DMG cho mỗi kiến trúc. Công bố hai hardlink `preview` và `darwin`, rồi đến manifest. Nếu gặp đích có sẵn, dừng và thu hồi các link vừa tạo. |
| `scripts/native/package.py` | Dùng chung hàm ghi manifest với Preview. Hàm tính digest đọc file theo khối, dùng được với Python 3.9 của macOS và giữ định dạng SHA-512 của feed Electron. |
| `.github/workflows/release.yml` | Chọn Preview trên mọi ref khi cả hai secret Developer ID đều trống. Job release so nội dung hai DMG ở Preview, tạo tên cố định cho Electron 2.4.2 và ký manifest cho cả hai kiến trúc Mac ở cả hai chế độ. Ghi chú release hướng dẫn cập nhật trong app và mở DMG thủ công lần đầu. |
| `scripts/native/test_macos_install.py` | Kiểm version, tên, kích thước và SHA-256 của DMG `darwin` ở cả hai chế độ. Với Preview, kiểm thêm SHA-256 của bản tải thủ công trước khi mount. |
| `scripts/native/__tests__/test_package.py` | Kiểm đúng ba file, inode dùng chung, nội dung manifest trên arm64 và x64. Kiểm lỗi xác minh, từng đích có sẵn và xung đột phát sinh khi đang đóng gói. |
| `.github/WORKFLOWS.md` | Ghi điều kiện chọn chế độ trên `develop`, secret cần cho mỗi chế độ và các asset của Preview. |
| `README.md` | Hướng dẫn dùng **Check for updates** từ macOS 2.6.0 và **Open Anyway** khi macOS chặn lần mở đầu sau khi cài thủ công. |
| `CHANGELOG.md` | Ghi trong mục 2.6.2 rằng người dùng macOS 2.6.0 và 2.6.1 sẽ tìm thấy bản cập nhật khi phát hành. |
| `docs/migration/native-implementation/native-code-88.md` | Ghi kết quả kiểm tra offline và bước xác nhận trên GitHub. |

`preview_only=true` tiếp tục ưu tiên Preview và chỉ tạo workflow artifact. Khi chạy phát hành bình thường, cấu hình chỉ có một trong hai secret Developer ID vẫn báo lỗi. Hardlink bảo đảm cùng inode lúc đóng gói. Sau khi tải artifact qua GitHub, job cài đặt và job phát hành so nội dung vì hai tên có thể đã thành hai file riêng.

Đối chiếu theo workflow `release-readiness` và `sync-docs`, hướng dẫn `viezan-doc-sync` cùng quy tắc `generate-code` và `viezan-product-engineering`. Phạm vi nghiệm thu local là công cụ đóng gói và workflow.

## Kiểm tra

Các lệnh chạy từ gốc checkout trên nhánh `codex/macos-preview-updates`.

| Lệnh | Kết quả |
| --- | --- |
| `python3 -m unittest discover -s scripts/native/__tests__ -p 'test_package.py'` | 15/15 đạt với Python 3.9.6. Test Preview giả lập các lệnh ký, tạo và xác minh DMG. |
| `python3 -m unittest discover -s scripts/native/__tests__ -p 'test_dev.py'` | 8/8 đạt với Python 3.9.6. |
| `python3.13 -m unittest discover -s scripts/native/__tests__ -p 'test_package.py'` | 15/15 đạt với Python 3.13.18. |
| `python3.13 -m unittest discover -s scripts/native/__tests__ -p 'test_dev.py'` | 8/8 đạt với Python 3.13.18. |
| `ruby -ryaml -e 'YAML.load_file(ARGV[0])' .github/workflows/release.yml` | Parse thành công, mã thoát 0. |
| `bash -n` trên ba đoạn `run` trích trực tiếp bằng lệnh bên dưới | Cả ba đạt. |
| `python3.13 /private/tmp/viezan-preview-88.6Zt7Hbzb/check_workflow.py` | Fixture offline chạy shell chọn mode và ký manifest từ YAML. Đạt 256/256 tổ hợp trên hai ref. Với khóa Ed25519 tạm, cả hai mode đều ký và xác minh bốn manifest, tạo đủ hai hardlink Electron. Bước ký từ chối DMG Preview thiếu, rỗng hoặc sai nội dung. |
| `python3.13 /private/tmp/viezan-preview-88.6Zt7Hbzb/check_install.py` | 11/11 ca đạt ở bước kiểm trước khi mount bằng fixture. Gồm hai mode hợp lệ, lỗi version, tên, size, SHA-256 và hai DMG Preview cùng kích thước nhưng khác nội dung. |
| `npm run check:docs` | Đạt, tài liệu tham chiếu đúng version 2.6.2. |
| `git diff --check` | Đạt. |
| `git diff --stat` và `git status --short --branch` | Tám file đã được Git theo dõi có thay đổi. Báo cáo này là file mới, chưa stage. |

```sh
ruby -ryaml - .github/workflows/release.yml <<'RUBY'
jobs = YAML.load_file(ARGV.fetch(0)).fetch("jobs")
steps = [
  ["version", "Select the macOS signing mode"],
  ["release", "Sign the update manifests"],
  ["release", "Create or update the release"]
]
steps.each do |job, name|
  script = jobs.fetch(job).fetch("steps").find { |s| s["name"] == name }.fetch("run")
  IO.popen(["bash", "-n"], "w") { |io| io.write(script) }
  abort(name) unless $?.success?
  puts name
end
RUBY
```

## Còn lại

Cần chạy **Package Native Release** trên GitHub sau khi thay đổi có mặt trên `develop`. Vì version đã là 2.6.2, có thể dùng **Run workflow** trên `develop` với `preview_only=false`. Lượt này mới kiểm chứng được chứng chỉ Preview thật, cài mới và nâng cấp trên runner Intel/Apple Silicon, cùng các asset `.dmg`, `.json`, `.json.sig` của bản phát hành. Sau khi v2.6.2 là release mới nhất, xác nhận **Kiểm tra cập nhật** từ macOS 2.6.0 và 2.6.1.

## Review

Claude chạy lại ngoài sandbox trên macOS: `test_package.py` 15/15, `test_dev.py` 8/8, YAML parse và
`git diff --check` đạt. Diff code đã đọc. Hai fixture `/private/tmp/viezan-preview-88.*` là file tạm của
Codex, không nằm trong repo.

Antigravity (`agy`) review độc lập, không có mục mức cao:

| Mục | Mức | Quyết định |
| --- | --- | --- |
| Thiếu cả hai secret Developer ID thì develop tự chuyển sang Preview, không báo lỗi | Trung | Giữ. Dự án không có Developer ID; thiếu một phần vẫn báo lỗi. Khi có Developer ID cần xem lại bằng cờ tường minh. |
| Tên cố định `Viezan-<v>-<arch>.dmg` cho Electron 2.4.2 trỏ tới bản Preview; release có ba bản sao DMG mỗi kiến trúc | Trung | Giữ. 2.6.0 cũng công bố DMG ad hoc dưới tên này. |
| Job release không đối chiếu lại manifest với DMG trước khi ký | Thấp | Giữ. Job `macos-install`, bắt buộc trước release, đã kiểm version, size và SHA-256 trên cùng artifact. |
