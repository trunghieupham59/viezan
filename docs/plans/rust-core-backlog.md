# Backlog: lõi Rust dùng chung

Nguồn việc duy nhất cho [kế hoạch Rust core](rust-core.md). Ngày tạo: 2026-12-19.

Cách dùng:

- Phiên mới bắt đầu từ [điểm vào](../migration/rust-core/README.md).
- Mỗi lúc một agent nhận một story, theo vai trong [`TEAM.md`](../agents/TEAM.md).
- Người nhận đổi trạng thái sang "Đang làm" trước khi sửa file, và sang "Xong"
  cùng lúc với báo cáo `docs/migration/rust-core/RC-NN.md`.
- Story của giai đoạn sau chỉ được cắt chi tiết khi giai đoạn trước qua cổng.
  Phần chưa cắt nằm ở mục "Epic chưa cắt".
- Mọi story mặc định kèm: không đổi hành vi người dùng thấy, không thêm phụ
  thuộc khi PO chưa đồng ý, không commit hay push khi PO chưa giao.

Trạng thái: `Chưa làm`, `Đang làm`, `Chờ PO`, `Xong`, `Huỷ`.

## Bảng

| ID | Story | Giai đoạn | Vai chính | Phụ thuộc | Trạng thái |
|---|---|---|---|---|---|
| RC-00 | Chốt kế hoạch, ADR và bộ agent | 0 | PM | — | Chờ PO |
| RC-01 | Kiểm kê module hai phía | 0 | Codex (đọc), PM duyệt | RC-00 | Chưa làm |
| RC-02 | Khung workspace Rust | 0 | Codex | RC-00 | Chưa làm |
| RC-03 | CI cho Rust trên ba hệ điều hành | 0 | Codex | RC-02 | Chưa làm |
| RC-10 | Fixture xác minh chữ ký cập nhật | 1 | Codex | RC-01 | Chưa làm |
| RC-11 | Xác minh chữ ký trong `viezan-core` | 1 | Codex | RC-02, RC-10 | Chưa làm |
| RC-12 | Cầu Swift và đổi ruột `NativeUpdates.swift` | 1 | Codex | RC-11 | Chưa làm |
| RC-13 | Cầu C++ và đổi ruột `NativeUpdates.cpp` | 1 | Codex | RC-11 | Chưa làm |
| RC-14 | Spike stream và huỷ qua ranh giới | 1 | Codex | RC-12, RC-13 | Chưa làm |
| RC-15 | Báo cáo số đo và cổng quyết định | 1 | PM | RC-14 | Chưa làm |
| RC-20 | Ghi chú thiết kế cho màn spike | 2 | Antigravity | RC-15 | Chưa làm |
| RC-21 | App spike Tauri với màn chat | 2 | Codex | RC-20 | Chưa làm |
| RC-22 | Đo và kiểm tay trên Windows, Linux | 2 | PO, PM | RC-21 | Chưa làm |
| RC-23 | Chốt ADR-0002 | 2 | PO | RC-22 | Chưa làm |

## Giai đoạn 0: nền

### RC-00: Chốt kế hoạch, ADR và bộ agent

- **Mục tiêu:** tài liệu kế hoạch, ADR-0001, ADR-0002 và agent `rust-core` nằm
  trên `develop`.
- **Vùng file:** `docs/plans/rust-core*.md`, `docs/adr/`, `docs/agents/`,
  `AGENTS.md`.
- **Nghiệm thu:** PO đọc và merge. `npm run check:agent` và `npm run check:docs`
  xanh.

### RC-01: Kiểm kê module hai phía

- **Mục tiêu:** biết chính xác module nào chuyển được, theo thứ tự nào, và hai
  bản hiện tại lệch nhau ở đâu.
- **Vùng file:** chỉ đọc `apps/macos/Sources/ViezanDomain/` và
  `apps/desktop-qt/*.cpp`, `*.h`. Chỉ ghi `docs/migration/rust-core/inventory.md`.
- **Nghiệm thu:**
  - Mỗi module có một dòng: file Swift, file C++, loại (thuần logic, mạng,
    trạng thái, gắn hệ điều hành), fixture hiện có, test hiện có.
  - Mỗi chỗ hai bản khác hành vi được ghi kèm vị trí file và dòng.
  - Bảng ở mục 4 của kế hoạch được sửa theo kết quả kiểm kê.
- **Kiểm tra:** PM đối chiếu ngẫu nhiên năm module với mã nguồn.

### RC-02: Khung workspace Rust

- **Mục tiêu:** repo build được một crate `viezan-core` rỗng.
- **Vùng file:** `Cargo.toml`, `Cargo.lock`, `rust-toolchain.toml`,
  `.cargo/config.toml`, `crates/viezan-core/`, `CONTRIBUTING.md`,
  `docs/migration/rust-core/README.md`.
- **Nghiệm thu:**
  - `viezan-core` có một hàm trả `contract_version` và một test.
  - Cargo build vào `.native-build/cargo` qua `.cargo/config.toml`. Không có
    thư mục `target/` ở gốc repo.
  - `rust-toolchain.toml` ghim một phiên bản cụ thể, kèm `clippy` và `rustfmt`.
  - Build với `--offline` chạy được trong sandbox của Codex sau khi crate đã
    được tải trước. Cách làm được ghi vào mục "Ràng buộc môi trường" của điểm vào.
  - Mục Verification của CONTRIBUTING có ba lệnh cargo.
- **Kiểm tra:** `npm run check:rust-env`, `cargo fmt --check`,
  `cargo clippy -- -D warnings`, `cargo test`.

### RC-03: CI cho Rust trên ba hệ điều hành

- **Mục tiêu:** mọi PR chạm `crates/` đều chạy ba lệnh cargo trên macOS,
  Windows và Linux.
- **Vùng file:** `.github/workflows/`, `.github/WORKFLOWS.md`,
  `.github/dependabot.yml`, `.github/labeler.yml`.
- **Nghiệm thu:** job xanh trên cả ba hệ điều hành, có cache Cargo, Dependabot
  theo dõi hệ sinh thái cargo, labeler gắn nhãn cho `crates/**`.
- **Kiểm tra:** lần chạy CI của chính PR này.

## Giai đoạn 1: spike FFI

Module được chọn là xác minh chữ ký bản cập nhật: nhỏ, không trạng thái, đã có
`contracts/native-workbench/update-signature-fixture.json`, và sai thì hậu quả
rõ ràng.

### RC-10: Fixture xác minh chữ ký cập nhật

- **Mục tiêu:** fixture đủ làm chuẩn cho ba bản hiện thực.
- **Vùng file:** `contracts/native-workbench/update-signature-fixture.json`,
  test cập nhật phía Swift và C++.
- **Hiện trạng:** fixture chỉ có một manifest hợp lệ với hai chữ ký. Bản Swift
  xác minh bằng CryptoKit (`UpdateSignatureTests.swift`), bản Qt bằng TweetNaCl
  trong `apps/desktop-qt/third_party/tweetnacl/`. Cả hai đã đọc fixture này.
- **Nghiệm thu:** fixture có thêm chữ ký sai, nội dung bị sửa, khoá sai, dữ
  liệu cắt cụt, base64 hỏng, đầu vào rỗng và chữ ký có khoảng trắng ở cuối. Bản
  Swift và bản C++ hiện tại đều qua. Chỗ lệch nhau được ghi lại và hỏi PO.
- **Kiểm tra:** `swift test --package-path apps/macos --filter Update`, shard
  cập nhật của `ctest`, `npm run check:resources`.

### RC-11: Xác minh chữ ký trong `viezan-core`

- **Mục tiêu:** bản Rust qua toàn bộ fixture của RC-10.
- **Vùng file:** `crates/viezan-core/`.
- **Nghiệm thu:** test đọc thẳng file fixture. Bản Rust không chấp nhận chữ ký
  nào mà bản Swift hoặc bản C++ từ chối. Crate mật mã được chọn có lý do,
  giấy phép và tình trạng bảo trì ghi trong báo cáo, và PO đã đồng ý thêm.
- **Kiểm tra:** ba lệnh cargo.

### RC-12: Cầu Swift và đổi ruột `NativeUpdates.swift`

- **Mục tiêu:** app macOS xác minh chữ ký bằng core, mã gọi phía trên không đổi.
- **Vùng file:** `crates/viezan-ffi-swift/`, `apps/macos/Package.swift`,
  `apps/macos/Sources/ViezanDomain/NativeUpdates.swift`, `scripts/native/build.py`.
- **Nghiệm thu:**
  - Chữ ký các hàm Swift công khai giữ nguyên.
  - `python3 scripts/native/build.py --target macos --configuration Debug --output .native-build/review`
    build core trước rồi mới build app, không cần bước tay.
  - Báo cáo ghi cách SwiftPM liên kết thư viện và lý do chọn.
  - Bản xác minh cũ bằng Swift bị xoá.
- **Kiểm tra:** `swift test --package-path apps/macos`, và lệnh build ở trên.

### RC-13: Cầu C++ và đổi ruột `NativeUpdates.cpp`

- **Mục tiêu:** app Qt xác minh chữ ký bằng core.
- **Vùng file:** `crates/viezan-ffi-qt/`, `apps/desktop-qt/CMakeLists.txt`,
  `apps/desktop-qt/NativeUpdates.cpp`, `NativeUpdates.h`,
  `apps/desktop-qt/third_party/tweetnacl/`.
- **Nghiệm thu:** chữ ký hàm C++ giữ nguyên, CMake tự build core, bản xác minh
  cũ bằng C++ và thư mục TweetNaCl bị xoá, CI xanh trên Windows và Linux.
- **Kiểm tra:** `cmake` và `ctest` theo CONTRIBUTING, trên Windows và Linux.

### RC-14: Spike stream và huỷ qua ranh giới

- **Mục tiêu:** chứng minh mục 3 của [hợp đồng FFI](rust-core-ffi.md) trước khi
  chuyển module mạng.
- **Vùng file:** `crates/`, test phía Swift và C++. Không chạm mã UI.
- **Nghiệm thu:**
  - Core có một thao tác stream giả phát các mẩu văn bản theo đồng hồ giả.
  - Test Swift và test C++ đều qua bốn trường hợp: chạy hết, huỷ giữa chừng,
    huỷ sau khi xong, lỗi giữa stream.
  - Không có sự kiện nào sau sự kiện cuối. Chạy lặp 200 lần không chập chờn.
  - Hợp đồng FFI được sửa theo những gì spike phát hiện.
- **Kiểm tra:** ba lệnh cargo, `swift test`, `ctest`.

### RC-15: Báo cáo số đo và cổng quyết định

- **Mục tiêu:** PO có đủ số liệu để chọn tiếp tục hoặc dừng.
- **Vùng file:** `docs/migration/rust-core/RC-15.md`, `docs/adr/0001-rust-shared-core.md`.
- **Nghiệm thu:** báo cáo có các số đo ở mục 9 của kế hoạch, danh sách vấn đề
  gặp phải, và khuyến nghị của PM. PO ghi quyết định vào ADR-0001.

## Giai đoạn 2: quyết định UI Windows/Linux

### RC-20: Ghi chú thiết kế cho màn spike

- **Mục tiêu:** màn spike đủ giống màn chat thật để so sánh công bằng.
- **Nghiệm thu:** ghi chú nêu các thành phần bắt buộc (composer, danh sách tin
  nhắn, markdown có code block và bảng, nền glass) theo
  `docs/design/screens/` và `resources/tokens.css`.

### RC-21: App spike Tauri với màn chat

- **Mục tiêu:** một app chạy được trên Windows và Linux, gọi `viezan-core`.
- **Vùng file:** `spikes/tauri-chat/`. Mã spike không vào bản phát hành.
- **Nghiệm thu:** màn chat stream markdown từ thao tác giả của RC-14, cuộn danh
  sách 200 tin nhắn, dùng token từ `resources/tokens.css`.

### RC-22: Đo và kiểm tay trên Windows, Linux

- **Mục tiêu:** số đo và nhận xét trên máy thật.
- **Nghiệm thu:** báo cáo có, cho cả spike và bản Qt hiện tại trên cùng máy:
  RAM lúc rảnh và với 200 tin nhắn, kích thước bộ cài, thời gian khởi động. PO
  kiểm tay: gõ tiếng Việt và tiếng Nhật trong composer, trình đọc màn hình, phím
  tắt, nền glass trên Windows 11 và trên Linux.

### RC-23: Chốt ADR-0002

- **Nghiệm thu:** PO ghi quyết định và lý do vào ADR-0002. Nếu chọn thay Qt,
  PM cắt Giai đoạn 4 và sửa các luật trình bày trong `AGENTS.md`.

## Epic chưa cắt

Cắt thành story sau khi RC-15 qua cổng và RC-01 có kết quả kiểm kê.

| Epic | Nội dung | Điều kiện bắt đầu |
|---|---|---|
| W1 | Module thuần logic, không trạng thái | RC-15 chọn tiếp tục |
| W2 | Dựng prompt, giao thức provider, tách đoạn | W1 xong |
| W3 | Provider mạng, stream thật, huỷ | W2 xong, RC-14 đã chứng minh hợp đồng |
| W4 | Lưu trữ, sao lưu, máy trạng thái phiên | W3 xong |
| UI mới | Từng màn theo `docs/design/screens/` | ADR-0002 chọn thay Qt |
| Dọn dẹp | Xoá mã trùng, cập nhật README và kiến trúc | W4 xong |
