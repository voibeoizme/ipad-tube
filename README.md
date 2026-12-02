# Tube cho iPad cũ

App xem YouTube chạy **riêng trên iPad** (iPad Air 1, iOS 12.5), không cần máy tính bật.

- Lõi viết bằng **Rust** (`core/`): tìm kiếm, kênh, video mới của kênh theo dõi, video liên quan, lấy luồng phát. Dùng thư viện [rustypipe](https://crates.io/crates/rustypipe).
- Giao diện **UIKit** (`ios/`), phát bằng **AVPlayer** có sẵn của iOS (toàn màn hình, tua, AirPlay, phát tiếp tiếng khi khoá máy).
- Không cần tài khoản Google, không quảng cáo. Kênh theo dõi, lịch sử, Xem sau lưu ngay trên iPad.

## Cài lên iPad (từ máy Windows)

Bạn không cần Mac. GitHub build sẵn file `TubeLite.ipa` (chưa ký), bạn dùng **Sideloadly** để ký bằng Apple ID của mình và cài.

1. Tải `TubeLite.ipa` ở mục **Releases → latest** của repo này.
2. Cài **iTunes cho Windows** bản tải từ trang Apple (không phải bản Microsoft Store) để Windows nhận iPad: <https://www.apple.com/itunes/download/win64>.
3. Tải **Sideloadly**: <https://sideloadly.io>, cài và mở.
4. Cắm iPad bằng cáp, mở khoá iPad, bấm **Tin cậy máy tính này** nếu được hỏi.
5. Trong Sideloadly: kéo `TubeLite.ipa` vào, chọn iPad, nhập **Apple ID** (nên dùng một Apple ID phụ), bấm **Start**. Nhập mật khẩu và mã xác thực 2 bước nếu được hỏi.
6. Trên iPad: **Cài đặt → Cài đặt chung → Quản lý thiết bị (Hồ sơ & Quản lý thiết bị)** → chọn Apple ID của bạn → **Tin cậy**.
7. Mở app **Tube**.

### Giới hạn 7 ngày

Với Apple ID miễn phí, app hết hạn sau **7 ngày** (mở lên sẽ thoát ngay). Khi đó cắm iPad và bấm Start lại trong Sideloadly với cùng file IPA. Dữ liệu (kênh, lịch sử) vẫn giữ nguyên.

- Sideloadly có tuỳ chọn **Automatic refresh** (ký lại tự động qua Wi‑Fi khi máy tính bật và cùng mạng), giúp đỡ phải cắm cáp.
- Có tài khoản Apple Developer (99 USD/năm) thì 1 năm mới phải ký lại.
- Apple ID miễn phí chỉ cài được tối đa 3 app tự ký cùng lúc.

## Dùng app

- **Trang chủ:** chip *Dành cho bạn* (gợi ý từ video đã xem/tìm, trộn với kênh theo dõi), *Mới tải lên* (2 tuần qua), *Kênh theo dõi*, và các mục Âm nhạc, Trò chơi, Tin tức, Công nghệ, Trực tiếp, Podcast.
- **Shorts:** vuốt dọc, tự lặp, bấm để dừng.
- **Tìm kiếm:** gợi ý khi gõ, lịch sử tìm kiếm, nút **Lọc** (sắp xếp, ngày đăng, thời lượng, loại, trực tiếp, có phụ đề). Kết quả có cả kênh và playlist. Dán link video/kênh/playlist cũng được.
- **Trang kênh:** Video, Shorts, Trực tiếp, Playlist. **Playlist:** Phát tất cả, Trộn.
- **Trang xem:** chất lượng, tốc độ 0.5x–3x, chỉ nghe tiếng, chương, bình luận (Hàng đầu/Mới nhất, có trả lời), bấm mốc thời gian trong mô tả/bình luận để tua, hàng chờ, tự phát tiếp, lặp lại (menu •••), chia sẻ link tại thời điểm đang xem, phụ đề (nút phụ đề của trình phát).
- **SponsorBlock:** tự bỏ qua / hiện nút / chỉ đánh dấu / tắt cho từng loại đoạn; vạch màu dưới video. **DeArrow** và **Return YouTube Dislike** bật/tắt trong Cài đặt.
- **Lọc nội dung:** ẩn Shorts, trực tiếp, video đã xem; chặn kênh (giữ lâu video) và từ khoá.
- **Tài khoản Google** (Thư viện → *Đăng nhập*): app hiện một mã, bạn vào youtube.com/activate (trên iPad hoặc điện thoại), nhập mã, chọn tài khoản. Sau đó có chip *Đề xuất (tài khoản)* ở Trang chủ, video mới từ kênh đăng ký, lịch sử, video đã thích, Xem sau, playlist của bạn, nút 👍 Thích, và nhập kênh đã đăng ký vào app. Theo dõi / bỏ theo dõi trong app đổi luôn trên tài khoản. Khi YouTube chặn trình phát ẩn danh, app tự phát bằng tài khoản.
- **Tải xuống** (giữ lâu video, hoặc nút *Tải xuống* ở trang xem): 720p/480p/360p hoặc chỉ tiếng; xem không cần mạng trong Thư viện › *Đã tải*.
- **Bản chép lời** (menu ••• ở trang xem): đọc phụ đề dạng chữ, lưu/chia sẻ tệp .txt hoặc .srt.
- **Trò chuyện trực tiếp:** nút 💬 khi xem video đang phát trực tiếp (chỉ đọc).
- **Thư viện:** Lịch sử (thanh đã xem tới đâu), Xem sau, **Cài đặt**: sáng/tối, 8 màu nhấn, nhớ tốc độ theo kênh, tạm dừng lịch sử, nhập/xuất danh sách kênh (NewPipe, FreeTube, OPML, Google Takeout CSV).

### Khi video không phát

Trong **Thư viện → Cài đặt → Cách phát**:

| Cách | Hoạt động |
|---|---|
| Tự động | HLS của YouTube (như app YouTube trên iPhone), đi qua proxy trong app. Lỗi thì tự thử cách khác. |
| Ghép DASH | App đọc luồng hình và tiếng riêng của YouTube rồi ghép thành HLS cho AVPlayer. |
| MP4 liền | Một tệp có cả hình lẫn tiếng, thường chỉ 360p. |
| HLS trực tiếp | iPad tự tải từ YouTube, không qua proxy. |

Từ bản 0.3.0 proxy tải video từng đoạn nhỏ (1–4 MB) thay vì một kết nối dài, tự thử lại khi mạng chập chờn và tự lấy link mới khi link cũ hết hạn. Nếu video đứng hình quá 15 giây, app tự nối lại đúng chỗ đang xem. Bản 60 khung hình bị bỏ khi có bản 30 khung hình cùng độ phân giải, vì iPad Air 1 dễ nóng máy và giật khi giải mã 60 fps.

Mọi kết nối tới YouTube đi qua proxy nhỏ trong app (127.0.0.1) dùng rustls, nên không bị lỗi chứng chỉ cũ của iOS 12.

YouTube thường xuyên đổi cách chặn app bên thứ ba. Khi app hỏng hàng loạt, cần cập nhật `rustypipe` trong `core/Cargo.toml`, đẩy lên GitHub để build lại, rồi cài lại IPA mới.

## Cấu trúc

```
core/                 Lõi Rust (staticlib cho iOS)
  src/api.rs          search, channel, feed, video, play
  src/proxy.rs        proxy HTTP nội bộ cho AVPlayer + ảnh
  src/dash.rs         đọc hộp sidx, tạo HLS fMP4 từ DASH
  src/ffi.rs          tube_init / tube_call / tube_free cho Swift
  src/bin/tubecli.rs  thử lõi trên máy tính
vendor/rquickjs-sys/  bản vá: thêm bindings cho aarch64-apple-ios
ios/                  App UIKit (XcodeGen: project.yml)
.github/workflows/    Build IPA trên macOS của GitHub
```

### Thử lõi trên máy tính

```
cd core
cargo run --bin tubecli -- search "nhạc lofi"
cargo run --bin tubecli -- play '{"id":"dQw4w9WgXcQ","q":720}'
cargo run --bin tubecli -- serve     # chạy proxy, mở link "url" trong VLC để thử
```

### Build

Mỗi lần đẩy lên nhánh `main`, GitHub Actions (máy macOS, Xcode 16) sẽ:

1. `cargo build --release --target aarch64-apple-ios` với `IPHONEOS_DEPLOYMENT_TARGET=12.0`
2. `xcodegen generate` rồi `xcodebuild` (không ký)
3. Đóng gói `TubeLite.ipa`, đăng vào Releases → `latest`

Chỉ dùng cho cá nhân. Ghi công và giấy phép bên thứ ba: [THIRD_PARTY.md](THIRD_PARTY.md).
