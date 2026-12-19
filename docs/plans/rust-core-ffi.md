# Hợp đồng ranh giới: `viezan-core` và lớp UI

Trạng thái: bản đầu, được kiểm chứng ở story RC-12 đến RC-14. Ngày: 2026-12-19.

Mọi mã đi qua ranh giới giữa Rust và Swift hoặc C++ phải theo các luật dưới
đây. Luật nào spike chứng minh là sai thì sửa tài liệu này trong cùng story,
không lặng lẽ làm khác đi. Bối cảnh: [kế hoạch Rust core](rust-core.md).

## 1. Công cụ

| Phía | Công cụ | Ghi chú |
|---|---|---|
| Swift | UniFFI | Hàm async của Rust thành `async` của Swift; Swift cài đặt trait của Rust qua callback interface, kể cả phương thức async có huỷ |
| C++ (khi còn Qt) | `cxx` | QObject vẫn viết bằng C++. Muốn phát tín hiệu từ luồng của core thì xếp hàng về luồng Qt trước |
| UI mới theo ADR-0002 | Lệnh và `Channel` của Tauri | Gọi thẳng `viezan-core`, không qua crate FFI |

Phiên bản từng công cụ được ghim và ghi trong báo cáo của story đầu tiên dùng nó.

## 2. Luật chung

1. **Không có logic trong lớp FFI.** Crate `viezan-ffi-*` chỉ chuyển kiểu và
   chuyển lời gọi.
2. **Panic không đi qua ranh giới.** Core trả `Result`. Lỗi không lường trước
   được bắt ở lớp FFI và đổi thành mã lỗi `internal`.
3. **Lỗi có kiểu và mã ổn định.** Mỗi lỗi là một enum có mã dạng chuỗi không
   đổi theo phiên bản. UI chọn chuỗi hiển thị từ `resources/locales/` theo mã.
   Core không trả câu chữ cho người dùng.
4. **Không có trạng thái toàn cục.** UI tạo một đối tượng core khi khởi động,
   giữ tham chiếu và truyền các dịch vụ nền tảng vào lúc tạo.
5. **Kiểu qua ranh giới là dữ liệu thuần.** Bản ghi, enum, chuỗi, số, mảng
   byte. Định danh là chuỗi. Thời điểm là số mili giây UTC kiểu `i64`.
6. **Phiên bản hợp đồng.** Core công bố `contract_version`. Lớp UI kiểm tra khi
   khởi động và từ chối chạy nếu không khớp.

## 3. Async, stream và huỷ

Phần này giữ nguyên các yêu cầu ở mục "Đa nhiệm" của
[kiến trúc migration](../migration/architecture.md).

1. **Mỗi sự kiện mang đủ định danh:** `session_id`, `operation_id`,
   `attempt_id`. Lớp UI bỏ qua sự kiện không khớp thao tác đang hiển thị, để kết
   quả trễ không ghi vào phiên khác.
2. **Snapshot lúc gửi.** Provider và model được chụp khi bắt đầu thao tác và đi
   kèm thao tác đó qua mọi lần thử lại, huỷ và đổi phiên.
3. **Stream qua listener.** Thao tác stream nhận một listener do UI cài đặt.
   Core gọi listener theo đúng thứ tự và kết thúc bằng đúng một sự kiện cuối:
   thành công, thất bại hoặc đã huỷ.
4. **Huỷ là lời gọi tường minh** theo `operation_id`, gọi nhiều lần vẫn an
   toàn. Sau sự kiện "đã huỷ" không còn sự kiện nào của thao tác đó.
5. **Luồng.** Listener được gọi trên luồng của core. Lớp UI tự chuyển về luồng
   chính trước khi chạm vào trạng thái giao diện.
6. **Áp lực ngược.** Core gộp các mẩu stream theo nhịp cố định thay vì gọi
   listener cho từng token. Nhịp cụ thể được chọn ở RC-14.
7. **Không tự thử lại.** Core không tự gọi lại provider có tính phí. Thử lại
   là hành động của người dùng và tạo `attempt_id` mới.

## 4. Dịch vụ nền tảng

Core cần hệ điều hành ở vài điểm. Mỗi điểm là một trait, cài đặt ở phía native
và truyền vào khi tạo core.

| Trait | Dùng để | Luật |
|---|---|---|
| Kho khoá | Lấy khoá API ngay trước khi gọi provider | Core không lưu khoá vào trạng thái, không ghi log, không đưa vào lỗi |
| Thư mục dữ liệu | Biết nơi đọc và ghi dữ liệu của app | Core không tự suy ra đường dẫn theo hệ điều hành |
| Đồng hồ | Lấy thời điểm hiện tại | Cho phép test tất định |

Thêm trait mới cần ghi vào bảng này trong cùng story.

## 5. Lưu trữ

- Ghi nguyên tử: ghi ra file tạm cùng thư mục rồi đổi tên.
- Một tiến trình ghi một kho dữ liệu. Bản dùng core và bản cũ không cùng ghi
  một file trong lúc chuyển đổi một module.
- Định dạng file trên đĩa không đổi trong story chuyển module. Đổi định dạng là
  một story riêng, có phiên bản schema và đường nâng cấp.

## 6. Kiểm thử ranh giới

Mỗi hàm mở qua FFI có ít nhất:

- Một test trong `viezan-core` chạy trên fixture ở `contracts/native-workbench/`.
- Một test phía Swift gọi qua cầu nối thật.
- Một test phía C++ gọi qua cầu nối thật, khi module còn dùng trên Qt.

Thao tác stream có thêm test cho: huỷ giữa chừng, huỷ sau khi xong, lỗi giữa
stream, và listener bị giải phóng trước khi thao tác kết thúc.
