# Kế hoạch: lõi Rust dùng chung (`viezan-core`)

Trạng thái: **đã chốt hướng, chưa có mã Rust**. Giai đoạn 0 bắt đầu sau khi tài
liệu này được merge. Ngày: 2026-12-19.

- Quyết định: [ADR-0001](../adr/0001-rust-shared-core.md) (chấp nhận, có cổng
  thoát) và [ADR-0002](../adr/0002-windows-linux-ui.md) (đề xuất, chờ spike).
- Việc cần làm: [backlog story](rust-core-backlog.md).
- Luật ở ranh giới core và UI: [hợp đồng FFI](rust-core-ffi.md).
- Agent: [`rust-core`](../agents/agent/rust-core/README.md).
- Bắt đầu một phiên làm việc: [điểm vào](../migration/rust-core/README.md).

Tài liệu này nối tiếp mục "Lõi: Rust library sau spike" trong
[kiến trúc migration](../migration/architecture.md). Ở đó Rust mới là ứng viên;
ở đây nó thành kế hoạch có giai đoạn, cổng ra và đường lui.

---

## 1. Vì sao làm

1. **Logic đang có hai bản.** `apps/macos/Sources/ViezanDomain` có 44 file
   Swift, khoảng 7.400 dòng. `apps/desktop-qt` có khoảng 8.400 dòng C++ làm
   cùng việc. Mỗi tính năng và mỗi lần sửa lỗi phải viết hai lần, và hai bản
   lệch nhau theo thời gian.
2. **AI viết phần lớn mã.** Một bản logic có fixture làm chuẩn thì bề mặt phải
   review nhỏ hơn hai bản viết bằng hai ngôn ngữ.
3. **Mở đường cho frontend nhẹ hơn trên Windows/Linux.** Khi logic đã nằm trong
   core, việc thay Qt (nếu ADR-0002 chọn vậy) chỉ còn là việc của lớp UI.

## 2. Mục tiêu và giới hạn

Mục tiêu:

- Một bản logic nghiệp vụ duy nhất, viết bằng Rust, dùng cho cả ba hệ điều hành.
- Hành vi người dùng thấy không đổi trong suốt quá trình chuyển.
- Chuyển từng module một. Sau mỗi story, nhánh `develop` vẫn phát hành được.
- Mọi quyết định dựa trên số đo ghi trong báo cáo, không dựa trên ước lượng.

Không nằm trong kế hoạch này:

- Viết lại UI macOS. SwiftUI/AppKit giữ nguyên.
- Thêm hoặc đổi tính năng. Story chuyển module không kèm thay đổi hành vi.
- Chuyển các helper trong `native/` (Swift, chỉ macOS). Việc này cần quyết định
  riêng sau khi core ổn định.
- Mobile, sidecar, HTTP server nội bộ.

## 3. Kiến trúc đích

```text
apps/macos (SwiftUI/AppKit)          apps/desktop-qt (QML)  hoặc UI mới theo ADR-0002
        │                                     │
  Swift adapter mỏng                    C++ adapter mỏng (chỉ khi còn Qt)
        │  UniFFI                             │  cxx
        └──────────────┬──────────────────────┘
                       │
              crates/viezan-ffi-*      ← chỉ chuyển kiểu, không có logic
                       │
              crates/viezan-core       ← logic, không biết UI và hệ điều hành
                       │
        trait dịch vụ nền tảng (kho khoá, thư mục dữ liệu, …)
                       │
        cài đặt bằng Swift / C++ / Rust theo từng hệ điều hành
```

| Thư mục | Chứa gì | Không chứa |
|---|---|---|
| `crates/viezan-core/` | Mô hình, chính sách, dựng prompt, giao thức provider, máy trạng thái phiên, lưu trữ | Kiểu FFI, lời gọi API hệ điều hành, mã UI |
| `crates/viezan-ffi-swift/` | Khai báo UniFFI và mã sinh cho Swift | Logic nghiệp vụ |
| `crates/viezan-ffi-qt/` | Cầu `cxx` cho C++ (chỉ tồn tại khi còn Qt) | Logic nghiệp vụ, QObject |
| `contracts/native-workbench/` | Fixture và chính sách làm chuẩn so sánh | Mã theo nền tảng |

Phía Qt dùng `cxx` thuần và giữ `WorkbenchBridge` làm QObject mỏng, không viết
lại QObject bằng CXX-Qt. Lý do: ADR-0002 có thể bỏ Qt, nên phần đầu tư vào cầu
Qt phải nhỏ nhất có thể.

## 4. Phân loại module

Bảng này phân loại **sơ bộ theo tên file**. Story RC-01 đọc mã và xác nhận lại
từng dòng trước khi bất kỳ module nào được chuyển.

| Đợt | Loại | Module (tên phía Swift / C++) | Vì sao xếp ở đây |
|---|---|---|---|
| W1 | Thuần logic, không trạng thái | Xác minh chữ ký trong `NativeUpdates`, `ModelCatalog`, `ModelLineup`, `CurrencyRates` (phần phân tích), `TextRepair`, `HabitSuggestions`, chính sách suy luận và dịch trong `contracts/` | Vào ra rõ, đã có hoặc dễ viết fixture |
| W2 | Thuần logic, có cấu trúc | Dựng prompt chat và từ điển, `CloudProtocol`, `Research`, `Interpretation` (tách đoạn), `SpeakerTurns`, `DictionaryEntry`, `LauncherTools` | Không có I/O nhưng nhiều nhánh |
| W3 | Mạng, stream, huỷ | `CloudProvider`, `LocalProvider`, `ProviderDiscovery`, `LocalRuntime`, `LocalModelManager`, `EdgeSpeech`, `ImageGeneration`, `ImageTranslation` | Cần hợp đồng async ở mục FFI |
| W4 | Trạng thái và lưu trữ | `Persistence` / `HistoryStorage`, `NativeBackup`, `Attachments`, `WorkbenchStore` / `WorkbenchDomain` | Phần lớn nhất và rủi ro nhất, làm sau cùng |
| — | Ở lại phía native | `CredentialStore`, `DesktopIntegration`, `NativeAudio`, `SystemAudioCapture`, `SelectedTextTarget` / `WindowsSelection`, `ThermalMonitor`, `FanProfiles`, `Applications` / `AppUninstall`, `SystemControls`, `NativeTTS` / `SpeechSynthesis`, `SystemAppearance` | Gắn với API hệ điều hành; core gọi qua trait khi cần |

## 5. Giai đoạn và cổng ra

| Giai đoạn | Việc | Cổng ra | Người quyết |
|---|---|---|---|
| 0. Nền | Kiểm kê module, khung workspace Rust, CI | `cargo` chạy xanh trên macOS, Windows, Linux | PM |
| 1. Spike FFI | Một module thật (xác minh chữ ký cập nhật) và một thao tác stream giả, gọi được từ Swift và C++ | Báo cáo RC-15 có số đo; PO chọn tiếp tục hoặc dừng | PO |
| 2. Quyết định UI Windows/Linux | Spike Tauri với màn chat thật, so với bản Qt hiện tại | ADR-0002 chuyển sang "Chấp nhận" hoặc "Bác bỏ" | PO |
| 3. Chuyển module | Các đợt W1 đến W4, mỗi module một story | Bản cũ của module bị xoá, test hai phía xanh | PM, PO nghiệm thu theo đợt |
| 4. UI Windows/Linux mới | Chỉ khi ADR-0002 chọn thay Qt | Ma trận nghiệm thu từng màn theo `docs/design/screens/` | PO |
| 5. Dọn dẹp | Xoá mã trùng, cập nhật README, CONTRIBUTING, kiến trúc | `npm run check:docs` xanh, không còn logic nghiệp vụ ngoài core | PM |

**Đường lui.** Hết Giai đoạn 1, nếu số đo không đạt thì dừng: xoá `crates/` và
hai cầu nối, giữ lại fixture mới. Chi phí bỏ đi là một module nhỏ. Từ Giai đoạn
3, mỗi module vẫn hoàn tác được bằng cách revert story của nó, vì API phía
Swift và C++ không đổi.

**Thứ tự Giai đoạn 2 và 3.** Giai đoạn 2 chạy trước khi nối nhiều module vào
Qt. Nếu ADR-0002 chọn thay Qt thì bản Qt đóng băng tính năng, chỉ nhận sửa lỗi,
và các module chỉ cần nối sang Swift cùng UI mới.

## 6. Cách chuyển một module

Mỗi module đi qua đúng các bước sau, mỗi bước là một commit kiểm tra được:

1. **Fixture trước.** Thêm hoặc mở rộng fixture trong
   `contracts/native-workbench/`, gồm cả đầu vào sai. Cả bản Swift và bản C++
   hiện tại phải qua fixture này. Chỗ nào hai bản cho kết quả khác nhau thì
   dừng lại, ghi vào báo cáo và hỏi PO bản nào đúng.
2. **Viết trong core.** Hiện thực trong `viezan-core`, test bằng chính fixture đó.
3. **Mở qua FFI.** Thêm vào cầu nối theo [hợp đồng FFI](rust-core-ffi.md).
4. **Đổi ruột, giữ vỏ.** Kiểu và hàm Swift hoặc C++ hiện có giữ nguyên chữ ký,
   phần thân gọi sang core. Mã UI không đổi.
5. **Chạy test từng nền tảng.** `cargo test`, `swift test`, `ctest` báo cáo riêng.
6. **Xoá bản cũ.** Chỉ sau khi bước 5 xanh trên mọi nền tảng còn dùng module đó.
7. **Báo cáo.** Ghi `docs/migration/rust-core/RC-NN.md` và cập nhật trạng thái
   trong backlog.

## 7. Build, CI và phụ thuộc

- Workspace Cargo ở gốc repo, `Cargo.lock` được commit, phiên bản toolchain ghim
  trong `rust-toolchain.toml`.
- Cổng chất lượng: `cargo fmt --check`, `cargo clippy -- -D warnings`,
  `cargo test`. Ba lệnh này vào CONTRIBUTING và CI ở story RC-02 và RC-03.
- `scripts/native/build.py` build thư viện tĩnh của core trước khi build app.
  Cách SwiftPM và CMake liên kết thư viện đó được chọn và ghi lại trong RC-12
  và RC-13.
- Mỗi crate mới cần lý do, giấy phép và tình trạng bảo trì ghi trong báo cáo
  story. Không thêm phụ thuộc khi PO chưa đồng ý, theo `AGENTS.md`.
- Cargo build vào `.native-build/cargo`, thư mục đã nằm trong `.gitignore`, cấu
  hình trong `.cargo/config.toml`. Mọi phiên dùng chung thư mục này; không tạo
  thêm thư mục build hay worktree.
- Sandbox của Codex không có mạng. Crate được tải trước ngoài sandbox, trong
  sandbox build với `--offline`. RC-02 kiểm chứng cách này.
- `npm run check:rust-env` cho biết máy đã đủ công cụ chưa. Lệnh chỉ đọc phiên
  bản, không cài gì.

## 8. Rủi ro

| Rủi ro | Dấu hiệu | Cách giảm |
|---|---|---|
| Ranh giới async, stream và huỷ khó hơn dự kiến | Test huỷ chập chờn, kết quả trễ ghi vào phiên khác | RC-14 thử riêng phần này trước khi chuyển module mạng |
| Build chậm và phức tạp hơn | CI tăng thời gian, build cục bộ lỗi theo máy | Ghim toolchain, cache Cargo trong CI, đo ở RC-15 |
| Hai bản logic hiện tại vốn đã khác nhau | Fixture lộ ra kết quả lệch | Bước 1 của mục 6: dừng và hỏi PO |
| Agent mở rộng phạm vi | Story chuyển module kèm đổi hành vi hoặc refactor | Luật trong `docs/agents/rule/rust-core/rules.json`, QA đọc diff |
| Bí mật lọt qua ranh giới | Khoá API xuất hiện trong log, fixture, báo cáo | Core chỉ lấy khoá lúc gọi qua trait, không giữ trong trạng thái |
| Các thư viện Ed25519 xử lý trường hợp biên khác nhau | CryptoKit, TweetNaCl và crate Rust cho kết quả khác nhau trên chữ ký không chuẩn | RC-10 đưa trường hợp biên vào fixture; bản Rust không được dễ dãi hơn hai bản hiện tại |
| Agent không build được trong sandbox | Cargo báo lỗi mạng hoặc lỗi ghi ngoài workspace | Tải crate trước, build `--offline`, RC-02 kiểm chứng |
| Kế hoạch kéo dài, hai kiến trúc cùng tồn tại | Module chuyển dở nhiều sprint | Một module chỉ "xong" khi bản cũ đã bị xoá |

## 9. Số đo phải ghi

Ghi ở RC-15, rồi ghi lại sau mỗi đợt:

- Kích thước app macOS và gói Windows/Linux trước và sau.
- Thời gian build sạch và build lại trên CI.
- Thời gian chạy `swift test`, `ctest`, `cargo test`.
- Số dòng logic Swift và C++ đã xoá, số dòng Rust thêm vào.

PO chốt ngưỡng chấp nhận tại cổng RC-15 dựa trên số đo thật.

## 10. Quy ước cho agent

- Chỉ nhận việc từ [backlog](rust-core-backlog.md), mỗi lúc một story, theo vai
  trong [`TEAM.md`](../agents/TEAM.md).
- Quyết định làm đổi kiến trúc phải có ADR trong [`docs/adr/`](../adr/README.md)
  trước khi viết mã.
- Fixture là chuẩn. Không sửa fixture để test xanh.
- Báo cáo tách riêng mã nguồn, test, build và nghiệm thu trên app thật. Không
  suy kết quả Windows hoặc Linux từ macOS.

## 11. Thế nào là xong

Một story xong khi:

- Tiêu chí nghiệm thu trong backlog đều đạt và lệnh kiểm tra đã chạy thật.
- Báo cáo `RC-NN.md` ghi lệnh, kết quả và phần chưa chạy kèm lý do.
- Trạng thái trong backlog đã cập nhật.
- Không còn mã chết do story tạo ra.

Cả kế hoạch xong khi không còn logic nghiệp vụ nào viết hai lần, và
`docs/migration/architecture.md` cùng README mô tả đúng kiến trúc mới.
