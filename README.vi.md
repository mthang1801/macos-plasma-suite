<div align="center">

# macOS Liquid Glass Plasma Suite

**Bộ giao diện lấy cảm hứng từ macOS cho KDE Plasma 6 trên Wayland** với các widget Liquid Glass, hiệu ứng mờ KWin và chuyển đổi trực tiếp giữa chế độ sáng và tối.

[English](README.md) · **Tiếng Việt**

[![Release](https://img.shields.io/badge/release-v1.2.0-0A84FF?style=for-the-badge)](https://github.com/mthang1801/macos-plasma-suite/releases/tag/v1.2.0)
[![KDE Plasma](https://img.shields.io/badge/KDE%20Plasma-6%20(Wayland)-1d99f3?style=for-the-badge&logo=kde)](https://kde.org/plasma-desktop/)
[![Fedora KDE](https://img.shields.io/badge/Fedora%20KDE-42%20–%2045-51A2DA?style=for-the-badge&logo=fedora&logoColor=white)](#phiên-bản-tương-thích-fedora-kde-4245)
[![License: MIT](https://img.shields.io/badge/license-MIT-30D158?style=for-the-badge)](LICENSE)
[![Widgets](https://img.shields.io/badge/widgets-6%20Plasmoids-BF5AF2?style=for-the-badge)](#cấu-trúc-monorepo)
[![Cài đặt](https://img.shields.io/badge/install-Quick%20start-FF9F0A?style=for-the-badge)](#cài-đặt-nhanh)

</div>

---

## Giới thiệu

**macOS Liquid Glass Plasma Suite** mang trải nghiệm màn hình Liquid Glass đồng nhất lên **KDE Plasma 6 Wayland**: Top Menu Bar tích hợp Global Menu lai, Control Center kiểu Tahoe có System Services và nút chuyển Dark/Light trực tiếp, Floating Dock phóng to mượt gắn phím `Meta` mở App Grid Launcher, Dynamic Island nở nguyên khối kiểu macOS 27 kèm **Phone Continuity (iPhone BLE ANCS + Android KDE Connect)**, Notification & Widgets Center trượt cạnh phải và Visual Intelligence (`Shift+Meta+Space`) OCR/quét QR cục bộ.

Widget và cấu hình giao diện nằm trong thư mục người dùng. Trình cài sao lưu thiết lập panel và theme. Dịch vụ Bluetooth LE tùy chọn cho iPhone cần quyền quản trị. Xem [Cài đặt nhanh](#cài-đặt-nhanh) để biết phần nào có sẵn và cách bật AI.

[![Xem video trải nghiệm bằng tiếng Anh, 1080p ở 60 fps](docs/media/promo-60fps.jpg)](docs/media/macos-plasma-suite-promo-60fps.mp4)

**[Xem video trải nghiệm](docs/media/macos-plasma-suite-promo-60fps.mp4)** · 1080p60 · 2:00 · Tiếng Anh

- **0:33 · Lịch Âm Việt Nam** — Lịch 2 dòng dương – âm tích hợp sẵn, hiển thị mùng 1, tháng nhuận `N` và chú thích khi rê chuột (ngoại tuyến 1900–2100).
- **0:59 · Live** — Sao chép mã OTP từ iPhone, xử lý cuộc gọi, trả lời tin nhắn Android, chia sẻ nội dung qua clipboard và tìm điện thoại.
- **1:31 · Island AI** — Hỏi thời tiết, gửi tiếp câu hỏi vào hàng đợi và xem nên mang gì khi đi Đà Lạt.
- **1:45 · Cài đặt 1 lệnh** — Tải mã nguồn và cài đầy đủ toàn bộ dự án chỉ với 1 lệnh `./scripts/setup-all.sh`.

<sub>Video quay trong phiên Plasma cách ly với điện thoại mô phỏng và hội thoại mẫu. Tương thích Fedora KDE 42–45 (Plasma 6.3–6.8), Arch và Debian/Ubuntu. Cảnh OCR dùng tư liệu demo của dự án. Xem bản gốc dài 1:30 trên [YouTube](https://www.youtube.com/watch?v=0JLFfjljgrY) hoặc [tải MP4](docs/media/macos-plasma-suite-promo.mp4). Nhạc [“Beauty Flow”](https://incompetech.com/) của Kevin MacLeod ([CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)) được biên tập theo thời lượng phim.</sub>

## Giao diện Dark & Light Mode

Hỗ trợ chuyển đổi trực tiếp giữa **Dark** và **Light** (`MacSequoia-Dark` / `MacSequoia-Light`, bề mặt KWin Blur, viền cửa sổ Aurorae, GTK 3/4, Dolphin và cả 6 widget Liquid Glass) ngay trên Control Center hoặc dòng lệnh mà **không** làm hỏng icon hay bố cục Floating Dock.

| Dark Mode (Liquid Glass Tối) | Light Mode (Liquid Glass Sáng mờ) |
|---|---|
| ![macOS Liquid Glass Plasma Suite Dark Mode](docs/media/preview-dark.png) | ![macOS Liquid Glass Plasma Suite Light Mode](docs/media/preview-light.png) |

![Demo chuyển đổi Dark và Light Mode trực tiếp](docs/media/demo-theme-switch.webp)

## Demo tính năng

### Tổng quan toàn Suite (Widgets A → F · App Grid)

![Tổng quan macOS Liquid Glass Plasma Suite](docs/media/demo-overview.webp)

### Island AI · Trò chuyện với Gemini ngay trên Island (bản xem trước, tùy chọn)

Island AI thêm tab thứ sáu để trò chuyện với Gemini qua Antigravity CLI. Làm đủ [hai bước cài đặt](#cài-đặt-nhanh) để bật tab này. Bản xem trước có giao diện tiếng Việt và hiện chỉ hỗ trợ máy của chủ dự án. Trên máy đó đã thử nhắn tin và sửa tin với CLI thật. Tệp, ghi âm và xóa cuộc trò chuyện mới được thử trong máy ảo.

**Hỏi tiếp khi Gemini đang trả lời.** Sau khi Gemini nhận tin, dòng **Đang suy luận…** hiện đến khi có chữ trả lời đầu tiên. Nhấn Enter để đưa câu hỏi tiếp theo vào hàng đợi. Ô nhập trống ngay. Bấm **Hủy** để đưa tin chờ trở lại ô nhập, hoặc để Island tự gửi khi câu trả lời trước kết thúc.

![Xếp hàng câu hỏi tiếp theo, hủy rồi gửi lại khi bảng thời tiết và các liên kết nguồn hiện dần](docs/media/demo-island-ai-queue.webp)

Các đoạn phim quay giao diện thật trong phiên ngoại tuyến, dùng hội thoại, câu trả lời và liên kết mẫu. Dữ liệu thời tiết và thời gian chờ chỉ để minh họa.

<details>
<summary>Xem cách sửa tin đã gửi</summary>

Đưa chuột lên tin nhắn, bấm biểu tượng bút chì, sửa nội dung rồi nhấn Enter để hỏi lại.

![Sửa câu hỏi về đồ cần mang theo để nói rõ sẽ đi bộ](docs/media/demo-island-ai-edit.webp)

</details>

<details>
<summary>Xem cách đính kèm tệp bằng @, đổi mô hình và mở lại cuộc trò chuyện</summary>

![Một câu hỏi, câu trả lời hiện dần, tệp đính kèm, menu mô hình, danh sách lịch sử và việc hỏi tiếp trong một cuộc cũ](docs/media/demo-island-ai.webp)

Để gửi ảnh cùng tệp, dán ảnh vào ô soạn tin. Kiểm tra các tệp đính kèm trước khi đồng ý gửi lần đầu.

![Chọn thư mục cho @, đính kèm tệp văn bản, dán ảnh, đồng ý gửi và dừng câu trả lời](docs/media/demo-island-ai-composer.webp)

</details>

Các trang chi tiết bên dưới viết bằng tiếng Anh, có giữ nguyên các nhãn tiếng Việt trên màn hình.

* **[Trò chuyện](docs/island-ai/README.md).** Cuộn ngang bảng rộng, mở liên kết bằng tên nguồn, sao chép và đánh giá câu trả lời. Có thể [đổi kích thước cửa sổ](#đổi-kích-thước-island) từ mọi tab.
* **[Soạn tin](docs/island-ai/composer.md).** Thêm ảnh, PDF và tệp văn bản bằng nút, kéo thả hoặc dán, tìm tệp bằng `@`, hỏi đồng ý trước khi gửi, dừng câu trả lời. Sửa lại tin đã gửi.
* **[Lịch sử](docs/island-ai/history.md).** Cuộc trò chuyện được lưu lại, có tìm kiếm, đổi tên, ghim, lưu trữ, xóa và tải xuống. Hỏi tiếp được trong cuộc cũ.
* **[Mô hình và giọng nói](docs/island-ai/models-voice.md).** Chọn mô hình Gemini và mức suy luận. Ghi âm rồi gửi đi.
* **[Quyền riêng tư](docs/island-ai/privacy.md).** Gửi gì tới Google và vào lúc nào, lưu gì trên đĩa (không mã hóa), môi trường cách ly.
* **[Giới hạn của chat](docs/island-ai/tools.md).** Island AI chạy cách ly. Bạn chọn tệp gửi kèm. Gemini không thể sửa tệp hay chạy lệnh trên máy.

Trong ô nhập, nhấn `↑` ở dòng đầu để hoàn tác và `↓` ở dòng cuối để làm lại. Dòng tự xuống do ô nhập hẹp cũng được tính. Bộ gõ và menu `@` được ưu tiên.

Đã thử bằng tài khoản thật trong máy ảo: chữ, ảnh, ghi chú, PDF, hai đoạn ghi âm giọng máy, đổi mô hình, dừng và quay lại một cuộc trò chuyện cũ. Micro thật chưa được thử.

**Trước khi trò chuyện thật:** Island yêu cầu CLI không dùng tín dụng trả phí. Island không kiểm tra được yêu cầu đó có được làm theo hay không, nên hãy tự tắt việc dùng thêm tín dụng AI (overages) trước: trong `agy`, gõ `/config` rồi tắt **Use AI Credits**, và làm tương tự trong ứng dụng Antigravity nếu bạn dùng ([chi tiết](docs/island-ai/privacy.md#what-goes-to-google-and-when), tiếng Anh).

Giao diện làm theo [bản vẽ đã duyệt](docs/specs/assets/2026-12-23-island-ai-v2.html). Công việc đi theo [kế hoạch](docs/superpowers/plans/2026-12-23-island-ai-ui-v2-history.md).

**Đo từ ngày 23 đến 25/12/2026** ([cách đo và giới hạn](island-ai/README.md#p05n7), tiếng Anh):

| Phép đo | Mục tiêu | Kết quả |
| --- | --- | --- |
| Trang đầu danh sách lịch sử, 1.000 cuộc (p95) | ≤ 50 ms | 0,50 ms, tìm kiếm 0,69 ms |
| Trang đầu của cuộc trò chuyện 1 MiB (p95) | ≤ 50 ms | 1,9 và 4,2 ms |
| Ghi một tin xuống đĩa (p95) | ≤ 20 ms | 4,5 đến 9,2 ms |
| Dựng lại chỉ mục, 50 MiB | ≤ 2 giây | nhiều nhất 0,36 giây, tệp đã có sẵn trong bộ đệm |
| Nén zip 50 MiB | ≤ 5 giây, thêm ≤ 8 MiB bộ nhớ | 0,24 đến 1,84 giây, 1,2 MiB |
| Bộ nhớ `plasmashell` tăng thêm, 40 chu kỳ | ≤ 128 KiB mỗi chu kỳ | cả 6 trên 6 lượt đo trong giới hạn |

Năm dòng đầu chỉ đo phần lưu lịch sử, không tính D-Bus hay phần vẽ. Ở các lượt đo bộ nhớ, cả 6 lượt đều kèm cảnh báo về mức tăng: `plasmashell` tăng thêm 23 đến 32 MiB, cao hơn ngưỡng 20 MiB mà bài đo bắt đầu cảnh báo. Phần lớn đến từ lần dùng đầu tiên. Các chu kỳ này mở tab và lịch sử, không gửi tin nào.

<details>
<summary><b>Chạy thử trong máy ảo</b> (dành cho người đóng góp)</summary>

Bạn cần KVM, một ổ đĩa Fedora 43 sạch do `island-ai/tests/baseline/render/prepare43.sh` tạo và tệp ISO live tương ứng. Mọi thay đổi trong máy ảo bị xóa khi đóng máy.

```bash
cd island-ai
# Câu trả lời viết sẵn: không cần tài khoản, không cần mạng
tests/agyvm/kde/interactive/run.sh "$iso" "$disk" demo
# Kiểm tra tự động, không cần đăng nhập (máy ảo cần có mạng)
tests/agyvm/kde/interactive/run.sh "$iso" "$disk" check
# Trò chuyện thật: đăng nhập trong máy ảo bằng tài khoản thử nghiệm riêng
tests/agyvm/kde/interactive/run.sh "$iso" "$disk" manual 0
```

Mỗi phiên thủ công cho gửi năm tin. Chỉ dùng nội dung giả. Đọc [hướng dẫn đầy đủ](island-ai/README.md#p05m) (tiếng Anh) trước khi chạy.

</details>

<details>
<summary><b>Thiết kế và số đo</b></summary>

* **Kế hoạch** · [Thiết kế Go + QML và tiêu chí phát hành](docs/specs/2026-12-16-island-ai.html).
* **Desktop** · [Lịch vẽ khung hình và độ trễ chữ](island-ai/README.md#p05g), [Trò chuyện và gõ tiếng Việt](island-ai/README.md#p05f), [Quyền sở hữu cửa sổ Wayland](island-ai/README.md#p05e), [số đo Qt Quick](island-ai/README.md#p02d), [benchmark tốc độ mở](island-ai/README.md#p02c) và [kiểm tra máy ít RAM](island-ai/README.md#p02b).
* **Agent** · [Giao diện mới và lịch sử](island-ai/README.md#p05n7), [Đính kèm, mô hình và giọng nói](island-ai/README.md#p05n6), [Kéo giãn tab và kiểm tra rò rỉ](island-ai/README.md#p05n5), [Bộ nhớ của bảng agent](island-ai/README.md#p05n4), [Môi trường cách ly của bảng agent](island-ai/README.md#p05n2), [Bản vẽ và kế hoạch](docs/specs/2026-12-16-island-ai.html#agent-panel), [Chạy thử tương tác trong máy ảo](island-ai/README.md#p05m), [Độ ổn định desktop](island-ai/README.md#p05l), [Khôi phục khi lỗi](island-ai/README.md#p05k), [Kế hoạch Ask Review / Auto](docs/specs/2026-12-16-island-ai.html#modes), [Dò MCP và cài đặt CLI](island-ai/README.md#p05j), [Bộ nhớ, CPU của CLI và máy ít RAM](island-ai/README.md#p05i), [Đăng nhập và sandbox KDE Live](island-ai/README.md#p05h1), [Số đo CPU và bộ nhớ khi không có mạng](island-ai/README.md#p05d), [Kiểm tra READ và SHARE](island-ai/README.md#p05c), [cách ly mạng](island-ai/README.md#p05b) và [bắt tay ACP không mạng](island-ai/README.md#p05a).

</details>

### 1. Liquid Glass Top Bar & Global Menu (`com.macosglass.topbar`)

Tích hợp Logo Menu, tên ứng dụng đang focus theo từng màn hình và Global Menu (`File / Edit / View / Window / Help`) hỗ trợ cả app xuất DBusMenu (qua bridge HTTP `org.kde.kappmenuview` kèm submenu & tìm kiếm Help) lẫn app không xuất DBusMenu trên nền kính KWin Blur không viền dưới.

![Top Bar & Global Menu](docs/media/demo-topbar.webp)

### 2. Tahoe Control Center, System Services & Dark/Light (`com.macosglass.controlcenter`)

Bố cục bong bóng nổi macOS 26 Tahoe với **System Services** (phát hiện tiến trình đang dùng camera/mic/quay màn hình), thanh trượt Display/Audio, thanh trượt **Liquid Glass** đồng bộ toàn Suite, thẻ **Now Playing** bấm mở đúng app, **Focus (DND)** và nút **Dark / Light** đặt ngay cạnh Bluetooth.

![Tahoe Control Center & System Services](docs/media/demo-controlcenter.webp)

### 3. Floating Dock, App Grid Launcher (`Meta`) & PipeWire Window Switcher (`com.macosglass.dock`)

Rê chuột dọc theo Dock để thấy từng biểu tượng phóng to, nảy lên rồi trở về kích thước ban đầu. Các biểu tượng bên cạnh cũng lớn dần theo con trỏ, còn tên ứng dụng hiện ngay phía trên. Bản quay trong Plasma sandbox dùng biểu tượng 56 px, bật **Parabolic hover zoom** ở mức **165%** và **Hover bounce**.

![Hiệu ứng nổi bọt khi rê chuột qua các biểu tượng trên Floating Dock](docs/media/demo-dock-hover.webp)

Dock còn hỗ trợ xem trước cửa sổ qua PipeWire, chuyển giữa các cửa sổ cùng ứng dụng và mở đúng `Downloads` hoặc `Trash` trong Dolphin. Kéo thả để sắp xếp các ứng dụng đã ghim. `dock-pin-bridge` sẽ đồng bộ thứ tự mới.

![Mở và thu nhỏ cửa sổ Dolphin từ Dock](docs/media/demo-dock.webp)

Nhấn `Meta` hoặc bấm Launchpad để mở **App Grid**.

![Liquid Glass App Grid Launcher Center](docs/media/demo-appgrid.webp)

### 4. Dynamic Island & Phone Continuity (`com.macosglass.island` + `continuity/`)

Bấm vào thanh nhỏ ở giữa mép trên màn hình để mở rộng **Dynamic Island** ngay tại chỗ trên Wayland. Các đoạn phim quay trong phiên Plasma riêng, dùng tệp mẫu, bản nhạc im lặng trong VLC và sự kiện điện thoại mô phỏng.

#### Đổi kích thước Island

Kéo một trong hai góc dưới để thay đổi cả chiều rộng lẫn chiều cao, hoặc kéo cạnh bên để chỉnh chiều rộng. Mọi tab dùng chung kích thước đã chọn, kể cả khi đóng rồi mở lại Island. Cửa sổ tự điều chỉnh theo diện tích màn hình và kích thước tối thiểu của từng tab. Trong bố cục mặc định, giới hạn là 600 × 800.

![Phóng to và thu nhỏ tab AI, chuyển sang Timer, đóng Island rồi mở lại Play và AI với kích thước đã lưu](docs/media/demo-island-resize.webp)

#### Play · Điều khiển nhạc

Tạm dừng, tua, phát tiếp, kéo thanh âm lượng và chuyển bài. Bấm tên ứng dụng, ảnh bìa hoặc tên bài hát để chuyển đến cửa sổ đang phát (`Raise()` hoặc `TaskManager`). Nếu trình phát cung cấp `xesam:url`, bạn có thể mở trang gốc ngay trong thẻ nhạc.

![Mở trình điều khiển nhạc từ Dynamic Island, chuyển bài rồi thu gọn về thanh hiển thị nhịp nhạc](docs/media/demo-island.webp)

#### Live · iPhone

Bấm banner Messenger để đọc toàn bộ tin nhắn trong **Live**. Bấm lại để thu gọn, sao chép mã OTP rồi từ chối cuộc gọi đến.

**Các nút điều khiển cuộc gọi** gửi lệnh về iPhone qua Bluetooth LE [ANCS](https://developer.apple.com/library/archive/documentation/CoreBluetooth/Reference/AppleNotificationCenterServiceSpecification/Specification/Specification.html). Nút nào xuất hiện tùy thuộc vào thao tác iOS cho phép trên từng thông báo. Bấm **Accept** để nhận cuộc gọi trên iPhone. Dynamic Island chưa hỗ trợ đàm thoại hoặc gọi video bằng loa, micro và webcam của máy tính.

![Mở và thu gọn tin Messenger, sao chép OTP rồi từ chối cuộc gọi từ iPhone](docs/media/demo-island-iphone.webp)

#### Live · Android và tác vụ nền

Trả lời Telegram ngay trong thẻ thông báo qua **KDE Connect**. Tạm dừng và tiếp tục sao chép tệp, rồi thu gọn Island để theo dõi tiến độ và xem mức pin tai nghe. **Live Activities** cũng hiển thị thông báo khi cắm hoặc rút sạc.

![Mở thông báo Telegram từ Pixel 9 và gõ câu trả lời ngay trong tab Live](docs/media/demo-island-android.webp)

#### Privacy và Timer

Xem ứng dụng nào đang dùng camera và micro, sau đó bắt đầu một phiên Pomodoro. Khi cả hai hoạt động cùng lúc, bấm biểu tượng đồng hồ cạnh chỉ báo quyền riêng tư để tạm dừng, thêm một phút hoặc tiếp tục đếm ngược.

![Kiểm tra quyền riêng tư, bắt đầu phiên 25 phút, tạm dừng, thêm một phút và tiếp tục](docs/media/demo-island-focus.webp)

#### Shelf · Kéo thả tệp

Kéo tệp từ Dolphin lên Island. Bỏ một tệp khỏi Shelf, bấm vào số tệp còn lại để mở lại danh sách rồi chọn **Clear**. Các tệp gốc vẫn ở nguyên trong thư mục.

![Kéo ba tệp vào Shelf, bỏ một tệp rồi dọn hai tệp còn lại khỏi danh sách](docs/media/demo-island-shelf.webp)

#### Tab Island AI (bản xem trước)

Xem [các đoạn phim về Island AI](#island-ai--trò-chuyện-với-gemini-ngay-trên-island-bản-xem-trước-tùy-chọn) và làm theo [bước 2 của hướng dẫn cài đặt](#2-bật-hoặc-cập-nhật-island-ai-bản-thử-nghiệm-tùy-chọn) để thêm tab thứ sáu.

### 5. Notification & Widgets Center (`com.macosglass.notifications`)

Pill ngày/giờ góc phải Top Bar kèm trạng thái Focus và badge thông báo chưa đọc; click vào (hoặc dùng phím tắt) để trượt mở **Notification & Widgets Center** Liquid Glass từ cạnh phải với thông báo gom nhóm, nút **Focus (DND)**, **Lịch tháng tương tác**, **Thời tiết**, **Pin & Thiết bị Bluetooth/KDE Connect**, và **World Clock**.

Tin nhắn có địa chỉ web sẽ có nút để mở địa chỉ đó. Khi có dịch vụ tuỳ chọn, Center còn lưu [lịch sử thông báo](#lịch-sử-thông-báo) trên đĩa.

Bấm tiêu đề nhóm để xem thêm thông báo. Bấm từng thông báo để mở đúng tin nhắn, email hoặc mục liên quan nếu ứng dụng gửi có hỗ trợ. Khi ứng dụng không cung cấp hành động mở, bảng chỉ có thể chuyển sang cửa sổ đang chạy mà KDE xác định được. Khi thu gọn, mỗi nhóm chỉ hiện tin mới nhất. Bấm thẻ iPhone trong bảng này hoặc trong **Dynamic Island → Live** để xem toàn bộ nội dung đã đồng bộ, rồi bấm lại để thu gọn. Bấm banner iPhone trên Island để mở trực tiếp tin đó trong Live.

![Mở trung tâm thông báo, chuyển tháng trên lịch và xóa thông báo chuyển tệp](docs/media/demo-notifications.webp)

### 6. Visual Intelligence (`com.macosglass.visualintelligence` — `Shift+Meta+Space`)

Lớp phủ Liquid Glass đóng băng màn hình toàn cảnh khi nhấn `Shift+Meta+Space` hoặc click biểu tượng Lens trên Top Bar: khoanh vùng màn hình để chạy **OCR cục bộ** (`libtesseract`), **quét mã QR/Wi-Fi/URL**, tách nhanh **Email / SĐT / Link / Mã màu `#RRGGBB`** và tuỳ chọn **Ask AI**.

![Chọn vùng chứa lời mời họp và xem nội dung được nhận dạng trong bảng OCR](docs/media/demo-visualintelligence.webp)

---

## Đồng bộ điện thoại (iOS & Android Continuity)

Kết nối **iPhone** và **Android** với Dynamic Island qua dịch vụ cục bộ `macos-continuity.service`. Thành phần Bluetooth LE cho iPhone chạy dưới dạng dịch vụ hệ thống. Bạn không cần máy chủ trung gian hay ứng dụng bên thứ ba trên iPhone.

![Tab Live hiển thị tin nhắn từ Pixel và iPhone, nội dung bộ nhớ tạm và cuộc gọi mô phỏng](docs/media/demo-continuity.webp)

<details>
<summary>Xem ảnh tổng quan độ phân giải cao (iPhone 16 Pro BLE ANCS + Android Pixel 9 KDE Connect)</summary>

![Tổng quan Phone Continuity — iPhone BLE ANCS và Android KDE Connect](docs/media/preview-continuity.png)

</details>

### Bảng so sánh tính năng: iPhone vs. Android

| Tính năng | iPhone (BLE ANCS + Shortcuts/Web) | Android (KDE Connect D-Bus) |
| --- | --- | --- |
| **Cần cài app thứ 3 trên điện thoại?** | **Không** (dùng Bluetooth + Safari / Phím tắt có sẵn của iOS) | **KDE Connect** (Google Play / F-Droid; hoặc dùng ngay Chrome `/setup`) |
| **Tin nhắn & Thông báo ứng dụng** | Tự chạy ngầm tức thì qua **Bluetooth LE ANCS** | Tức thì qua **KDE Connect D-Bus** |
| **Tự động tách mã OTP 1 chạm** | Tự nhận mã OTP 4–8 số + nút xanh **Copy OTP 1 chạm** | Tự nhận mã OTP 4–8 số + nút xanh **Copy OTP 1 chạm** |
| **Thông báo cuộc gọi đến** | Banner cuộc gọi thoại và video có nút `Accept` hoặc `Decline` khi iOS cho phép | Banner cuộc gọi có nút `Mute` để tắt chuông |
| **Trả lời nhanh & Xoá thông báo từ xa** | **Xoá (`×`)** đồng bộ trực tiếp trên iPhone | **Trả lời nhanh (`Reply`)** ngay trên thẻ + **Xoá (`×`)** từ xa |
| **Clipboard 2 chiều (Copy / Paste)** | Trình duyệt `/setup` hoặc **Chạm mặt sau** (`×2` Gửi / `×3` Dán) qua Apple Shortcuts | **Tự động 100% cả 2 chiều** + đẩy ngay khi bấm **`Send`** |
| **Pin, Sạc & Tìm điện thoại** | Hiển thị mức pin iPhone qua BLE GATT | Hiển thị pin + biểu tượng **sạc `⚡%`** + nút **`Ring`** (đổ chuông tìm máy) |
| **Tự động kết nối lại** | Tự nối lại **chỉ cần Bluetooth** (thông báo, cuộc gọi & pin) | Tự nối lại khi **cùng mạng Wi-Fi / LAN** |

### Hướng dẫn ghép nối chi tiết từng bước

#### Bước 1 — Bật & kiểm tra dịch vụ Continuity trên KDE Linux (chỉ làm 1 lần duy nhất)

Bộ cài bật `macos-continuity.service` khi đã có đủ thư viện và phiên systemd của người dùng. Hãy kiểm tra trạng thái trước khi ghép đôi. Nếu trình cài bỏ qua bước này, hãy bổ sung thư viện còn thiếu rồi chạy lệnh cài riêng.

```bash
# Cài đặt & bật dịch vụ user-space systemd (tự in mã QR ghép nối)
./scripts/setup-continuity.sh --install

# Hiện lại mã QR bất cứ lúc nào (hoặc bấm nút "QR Pair" trong Dynamic Island -> tab Live)
./scripts/setup-continuity.sh --qr

# Kiểm tra trạng thái kết nối thực tế của cả iPhone (ANCS) và Android (KDE Connect)
./scripts/setup-continuity.sh --status
```

#### Bước 2 — Ghép nối iPhone qua Bluetooth để nhận tin nhắn, OTP và thông báo cuộc gọi

1. Đảm bảo `macos-continuity.service` đang chạy (`./scripts/setup-continuity.sh --status` hiện `BLE Adv: True`).
2. **Ghép đôi từ phía iPhone** *(quan trọng: **không** bấm "Add New Device" từ KDE Bluetooth, vì cách đó chỉ ghép Bluetooth Classic âm thanh `BR/EDR` mà không tạo khoá BLE ANCS)*:
   * Trên **iPhone**, mở **Cài đặt → Bluetooth** → nhìn xuống mục **Thiết bị khác (Other Devices)** và chạm vào tên máy Linux (`<hostname>`, ví dụ `fedora`).
   * Bấm **Ghép đôi (Pair)** trên cả iPhone & thông báo Bluetooth KDE, rồi bấm **Cho phép (Allow)** khi iOS hỏi chia sẻ thông báo *(hoặc chạm **`ⓘ`** bên cạnh tên máy → bật **Chia sẻ thông báo hệ thống** / Share System Notifications)*.
   * *(Nếu trước đó bạn từng ghép máy tính theo kiểu Bluetooth Classic nên không thấy hiện ở Thiết bị khác, hãy bấm **`ⓘ` → Quên thiết bị này** trên iPhone và xoá thiết bị cũ trên KDE / `bluetoothctl remove <MAC>`, rồi ghép mới từ iPhone.)*
3. Dynamic Island có thể hiển thị tin nhắn được chia sẻ, mã OTP, thông báo cuộc gọi thoại và video FaceTime cùng mức pin iPhone. Dịch vụ tự kết nối lại qua BLE khi iPhone ở gần máy.

> **Vì sao bước cài hỏi `sudo` một lần:** sau khi khởi động lại máy, BlueZ cho iPhone đã ghép đôi nối cả bằng Bluetooth cổ điển. iPhone sẽ ưu tiên đường đó, và ở đó nó báo có tin nhưng không bao giờ gửi nội dung. Vì vậy bước cài thêm một dịch vụ hệ thống nhỏ, `macos-iphone-le.service`, giữ iPhone đã ghép đôi ở Bluetooth LE mỗi khi Bluetooth khởi động. Tai nghe và thiết bị khác không bị ảnh hưởng.
> **Đổi lại:** iPhone không dùng máy tính làm loa hay nghe gọi được. Muốn dùng lại, chạy `./scripts/setup-iphone-le.sh --uninstall`, hoặc cài bằng `./scripts/setup-continuity.sh --install --no-iphone-le`.
> Nếu không thấy tin nữa, xem `./scripts/setup-iphone-le.sh --status`. Nếu dịch vụ chưa có, chạy `./scripts/setup-iphone-le.sh --install` trong terminal.

#### Bước 3 — Bật Copy / Paste (Clipboard 2 chiều) cho iPhone (không cần app thứ 3)

> Do iOS giới hạn không mở giao thức Bluetooth chia sẻ Clipboard cho thiết bị ngoài Apple, Clipboard 2 chiều hoạt động qua cầu nối mạng LAN / Tailscale cục bộ (`http://<hostname>.local:8765`).

1. Đảm bảo iPhone và máy tính KDE dùng **cùng mạng Wi-Fi** (hoặc **Tailscale**).
2. Mở Camera iPhone quét mã QR từ lệnh `./scripts/setup-continuity.sh --qr` (hoặc bấm **`QR Pair`** trong Dynamic Island → tab **Live**) để mở trang **`/setup`** trên Safari.
3. Chọn 1 trong 2 cách (hoặc dùng song song cả 2):

* **Cách A — Gửi / Nhận ngay trên trình duyệt (không cần tạo Shortcut):**
  * Dán hoặc gõ văn bản, đường link, mã code vào ô nhập ngay mục 1 trên trang `/setup` → bấm **Gửi lên KDE** (trên Linux bấm `Ctrl+V` là dán được ngay), hoặc bấm **Lấy từ KDE** → **Copy về iPhone**.
  * *Mẹo:* Bấm nút **Chia sẻ (Share)** của Safari → **Thêm vào MH chính** để mở nhanh như ứng dụng riêng.

* **Cách B — Gõ mặt lưng siêu nhanh (`Chạm 2 lần` = Gửi, `Chạm 3 lần` = Dán) bằng Apple Shortcuts:**
  1. Trên trang `/setup`, bấm nút **Copy URL Phím tắt** (sao chép sẵn đường link mDNS `http://<host>.local:8765/api/v1/clipboard?token=...` — **không cần nhập phần Tiêu đề / Headers**, và đổi mạng Wi-Fi/đổi IP LAN vẫn tự tìm thấy máy).
  2. **Tạo phím tắt `Send to KDE` (gọn chỉ 1 tác vụ — tránh Shortcuts tự nối nhầm biến Bảng ghi nhớ vào ô URL):**
     * Mở app **Phím tắt** (*Shortcuts*) → bấm **`+`** → đặt tên là **`Send to KDE`**.
     * Chỉ cần thêm **1 tác vụ**: **`Lấy nội dung của URL`** (*Get Contents of URL*) → chạm vào chữ `URL` và dán **URL Phím tắt** vừa copy ở trên.
     * Bấm mũi tên mở rộng **`>`** → chọn **Phương thức** (*Method*) = **`POST`** → **Yêu cầu nội dung** (*Request Body*) = **`Tệp`** (*File*) → chạm ô **`Tệp`** chọn biến hệ thống **`Bảng ghi nhớ`** (*Clipboard*). Để trống phần **Tiêu đề**.
     * *(Tuỳ chọn)* Thêm tác vụ **`Rung thiết bị`** (*Vibrate Device*) ở cuối để iPhone rung nhẹ báo gửi thành công mà không bật hộp thoại JSON.
  3. **Tạo phím tắt `Paste from KDE` (2 tác vụ):**
     * Bấm **`+`** → đặt tên là **`Paste from KDE`**.
     * Thêm tác vụ **`Lấy nội dung của URL`** → dán cùng **URL Phím tắt** (giữ nguyên **Phương thức: `GET`**).
     * Thêm tác vụ **`Sao chép vào bảng nhớ tạm`** (*Copy to Clipboard*) → *(tuỳ chọn)* thêm **`Rung thiết bị`**.
  4. **Gán vào Chạm mặt sau (Back Tap):** Vào **Cài đặt → Trợ năng → Cảm ứng → Chạm mặt sau** → cuộn xuống cuối trang (nhóm **Phím tắt**) → gán **Chạm 2 lần** = `Send to KDE` và **Chạm 3 lần** = `Paste from KDE`.

#### Bước 4 — Ghép nối Android (Tự động 100% qua KDE Connect)

1. Trên điện thoại **Android**, cài ứng dụng **KDE Connect** (Google Play / F-Droid) và kết nối cùng Wi-Fi với máy tính KDE.
2. Bấm nút **`Pair`** ngay trong **Dynamic Island → tab Live** (hoặc mở `kdeconnect-app` / System Settings → KDE Connect) rồi chấp nhận ghép đôi trên cả 2 thiết bị.
3. Bật các plugin **Clipboard**, **Notification Sync**, **Telephony** và **Find My Phone** — toàn bộ thông báo Android (kèm tách mã **OTP 1 chạm**, **Trả lời nhanh inline**, **Xoá từ xa**), cuộc gọi đến (**Mute**), pin/sạc **`⚡%`**, **Ring tìm máy** và Clipboard 2 chiều sẽ tự động đồng bộ lên Dynamic Island!
   *(Điện thoại Android không cài KDE Connect vẫn mở được trang `/setup` bằng Chrome để dùng Web Clipboard ngay lập tức.)*

#### Kiến trúc Bảo mật & Quyền riêng tư

* **Chỉ hoạt động trong mạng cục bộ:** Cổng LAN API (`0.0.0.0:8765`) áp dụng tường lửa IP chỉ cho phép loopback, mạng LAN riêng RFC1918 (`192.168.0.0/16`, `10.0.0.0/8`, `172.16.0.0/12`), link-local và Tailscale (`100.64.0.0/10`).
* **Khoá bí mật 256-bit:** Lưu với quyền `0600` tại `~/.config/macos-plasma-suite/continuity.json`, đối chiếu an toàn bằng `hmac.compare_digest` (hỗ trợ `?token=`, `Authorization: Bearer ...`, và `X-Continuity-Token`).
* **Bridge QML chỉ mở trên loopback:** Dynamic Island chỉ giao tiếp nội bộ qua `127.0.0.1:18765` bằng long-polling siêu nhẹ — hoàn toàn không có server cloud hay dịch vụ trung gian bên ngoài.

---

## Cài đặt nhanh

Chạy lệnh bằng tài khoản thường trong phiên Plasma 6 Wayland và chờ panel hiện đầy đủ.

### Cài đầy đủ chỉ với 1 lệnh (khuyên dùng)

Để cài **trọn bộ mọi tính năng chỉ trong 1 lệnh duy nhất** trên **Fedora KDE 42–45** (cũng như Arch, Debian/Ubuntu Plasma 6) — tự cài gói hệ thống/runtime còn thiếu (Theme, `qt6-qttools`, Darkly đúng chuẩn ABI theo bản Fedora, OCR tiếng Việt/Anh, Phone Continuity, phụ thuộc Island AI), giao diện macOS Tahoe, đủ 6 widget Liquid Glass (bật sẵn **Lịch Âm Việt Nam**), `macosglass-agent`, Top Bar + Floating Dock + phím tắt, Phone Continuity và **Island AI** (khi có Go & `agy`), chỉ khởi động lại Plasma 1 lần ở cuối:

```bash
git clone https://github.com/mthang1801/macos-plasma-suite && ./macos-plasma-suite/scripts/setup-all.sh
```

Hoặc ngay trong thư mục dự án đã tải sẵn:

```bash
./scripts/setup-all.sh --dry-run   # xem trước toàn bộ các bước, không sửa file nào
./scripts/setup-all.sh             # cài đầy đủ + khởi động lại Plasma 1 lần
```

`setup-all.sh` gọi `scripts/install-suite.sh --full --restart`, tự động sao lưu cấu hình cũ trước khi áp dụng, và hỗ trợ tuỳ chỉnh thêm như `--theme-mode light`, `--all-screens`, `--skip-island-ai`, `--skip-packages`, `--no-restart`, `--restore` hoặc `--uninstall`.

### Phiên bản tương thích (Fedora KDE 42–45)

| Fedora KDE | Plasma / Qt6 | Cài đặt Darkly & Style Qt6 | D-Bus & Viền cửa sổ |
| --- | --- | --- | --- |
| **Fedora 42** | Plasma 6.3–6.5 · Qt 6.9 | RPM đi kèm `public/darkly-0.5.21.fc42.x86_64.rpm` (hoặc COPR cho `aarch64`), tự fallback Kvantum | `qt6-qttools` (`qdbus-qt6`), tự nhận `aurorae` / `aurorae.v2` |
| **Fedora 43** | Plasma 6.5–6.7 · Qt 6.10 | `deltacopy/darkly` COPR đúng ABI (`fedora-43`), tự fallback Kvantum | `qt6-qttools` (`qdbus-qt6`), `org.kde.kwin.aurorae.v2` |
| **Fedora 44** | Plasma 6.6–6.8 · Qt 6.11 | `deltacopy/darkly` COPR đúng ABI (`fedora-44`), tự fallback Kvantum | `qt6-qttools` (`qdbus-qt6`), `org.kde.kwin.aurorae.v2` |
| **Fedora 45** | Plasma 6.8+ · Qt 6.12 | `deltacopy/darkly` COPR đúng ABI (`fedora-45`), tự fallback Kvantum | `qt6-qttools` (`qdbus-qt6`), `org.kde.kwin.aurorae.v2` |

Các bản phân phối Plasma 6 Wayland khác (Arch Linux `pacman`, Debian/Ubuntu `apt-get`) cũng được `setup-all.sh` hỗ trợ với Kvantum/Darkly và `qdbus-qt6` / `qdbus6`.

### Cài từng bước (chỉ trong thư mục người dùng)

Nếu muốn bỏ qua bước cài gói hệ thống và bắt đầu với Dynamic Island 5 tab (cài riêng Island AI sau), dùng trực tiếp `install-suite.sh`:

Trình cài mặc định kiểm tra `unzip`, `kwriteconfig6`, `kpackagetool6`, `jq`, `python3` và `qdbus` hoặc `qdbus-qt6`. Hãy đọc cảnh báo của lệnh `--dry-run` trước khi cài. Nếu thiếu thành phần tùy chọn, một số tính năng có thể chưa dùng được dù trình cài đã chạy xong.

```bash
./scripts/install-suite.sh --dry-run
./scripts/install-suite.sh --verbose --restart
```

[Trình cài đặt](scripts/install-suite.sh) sao lưu cấu hình panel và giao diện, cài theme, 6 widget (kèm Lịch Âm Việt Nam) và cầu nối ghim ứng dụng vào Dock, thiết lập panel, hiệu ứng kính và phím tắt rồi khởi động lại Plasma. **Dynamic Island mặc định có 5 tab** trừ khi truyền `--with-island-ai` hoặc `--full`. Tất cả các tab đều cho phép kéo giãn và ghi nhớ kích thước chung.

| Thành phần | Cách kiểm tra |
| --- | --- |
| Visual Intelligence, clipboard và thông báo | Kiểm tra Spectacle, Pillow cho Python, Tesseract cùng dữ liệu ngôn ngữ cần nhận dạng, `wl-copy` và `notify-send`. Nếu thiếu công cụ, trình cài chỉ cảnh báo. |
| System Services và lịch sử thông báo | Trình cài dùng Cargo để biên dịch agent. Nếu biên dịch lỗi, quá trình cài vẫn có thể hoàn tất. Kiểm tra bằng `./scripts/setup-agent.sh --status`. |
| Phone Continuity | Cần hai mô-đun Python `dbus_next`, `aiohttp` và phiên systemd của người dùng. Dịch vụ Bluetooth LE cho iPhone cần `sudo`. Dùng `--skip-continuity` nếu muốn bỏ qua. Kiểm tra bằng `./scripts/setup-continuity.sh --status`. |
| Island AI | Tab thứ 6 dùng dịch vụ riêng. Làm tiếp bước 2 để cài hoặc cập nhật. |

### 2. Bật hoặc cập nhật Island AI (bản thử nghiệm, tùy chọn)

Sau khi cài mới, chờ panel hiện lại và kiểm tra 5 tab. Đọc [yêu cầu cài đặt](docs/island-ai/README.md#what-you-need), chuẩn bị Go 1.27 trở lên và đăng nhập Antigravity CLI (`agy`). Tắt [tín dụng trả phí khi vượt hạn mức](docs/island-ai/privacy.md#what-goes-to-google-and-when) trước khi trò chuyện. Đợi câu trả lời đang chạy kết thúc và sao lưu các chỉnh sửa riêng. Trình cài thay toàn bộ widget Island và hỏi trước khi khởi động lại Plasma.

```bash
go -C island-ai mod download
./scripts/setup-island-ai.sh
./scripts/setup-island-ai.sh --status
```

Kiểm tra phiên bản đã cài khớp với mã nguồn. Mở tab **AI** để sửa tin đã gửi, xem trạng thái suy luận, xếp hàng tin nhắn, bấm **Hủy** từng tin chờ, cuộn ngang bảng và mở liên kết bằng tên nguồn. AI dùng chung kích thước với các tab còn lại.

**Nếu đã cài AI**, trình cài bộ widget chỉ thử khôi phục tab khi phiên bản dịch vụ khớp. Nếu khác phiên bản, bạn có thể chỉ thấy 5 tab. Hãy chạy lại bước 2 sau khi tải mã AI mới để cập nhật cả dịch vụ. Nếu chỉ cập nhật AI, có thể bỏ qua bước 1.

Để chỉ gỡ AI và giữ lịch sử trò chuyện, chạy `./scripts/setup-island-ai.sh --remove`. Khi bạn gỡ cả bộ widget, trình gỡ cũng xóa dịch vụ AI và giữ lại lịch sử.

### Tùy chọn khác

Để chỉ cài giao diện, chạy `./scripts/setup-macos-theme.sh --mode dark --style auto`.

Chuyển nhanh Dark ↔ Light bằng dòng lệnh (giữ nguyên Dock, bố cục panel và hình nền riêng của bạn):

```bash
./scripts/switch-theme.sh toggle   # hoặc: dark | light | status
```

Các tuỳ chọn thường dùng của `install-suite.sh`:

* `--full` / `--all`: cài trọn bộ mọi tính năng chỉ với 1 lệnh (cấu hình mặc định của `scripts/setup-all.sh`: gói runtime, theme, 6 widget + Lịch Âm, agent, continuity, Island AI và khởi động lại Plasma 1 lần).
* `--with-island-ai` / `--skip-island-ai`: bật hoặc bỏ qua tab thứ 6 Island AI ngay trong `install-suite.sh`.
* `--skip-theme`: bỏ qua bước thiết lập theme macOS, chỉ cài widget & bố cục panel.
* `--theme-mode dark|light` và `--theme-style auto|darkly|kvantum|breeze`: chọn giao diện sáng/tối và Application Style Qt/KDE.
* `--topbar-height 34 --topbar-bg` / `--transparent-topbar`: chỉnh chiều cao và kiểu nền Top Bar (mặc định trong suốt không viền chuẩn Tahoe).
* `--glass-level 35 --tint auto`: chọn mức độ mờ kính (`0–100`) và sắc thái (`auto`, `clear`, `dark`, `light`, `keep`) đồng bộ cho cả 6 widget.
* `--all-screens`: áp dụng Top Panel + Floating Dock trên mọi màn hình đang kết nối.
* `--dock-backdrop blur|popout`: chọn nền Dock KWin Blur hoặc popout.
* `--skip-continuity` / `--with-continuity`: bỏ qua hoặc bật cài dịch vụ Phone Continuity `macos-continuity.service` (mặc định tự bật khi có sẵn `dbus_next` & `aiohttp`). Kèm theo `macos-iphone-le.service`, phần này cần `sudo`.
* `--skip-agent`: không build, không cài và không cập nhật `macosglass-agent` (xem bên dưới). Khi không có dịch vụ này thì không có sự kiện System Services và không có lịch sử thông báo; bản đã cài từ trước vẫn chạy và lưu tiếp.
* `--with-packages` / `--with-boot-themes`: tuỳ chọn opt-in (cần `sudo`) cài thêm RPM Fedora còn thiếu hoặc theme SDDM/Plymouth.
* `--restore --restart` / `--uninstall`: khôi phục bản backup (theme + panel) trước đó hoặc gỡ toàn bộ bộ widget.

| Phím tắt / Thao tác | Tính năng mở ra |
| --- | --- |
| `Meta` (Windows) / `Alt+F1` | Mở **App Grid Launcher Center** (Dock) |
| `Shift+Meta+Space` | Mở **Visual Intelligence** (OCR cục bộ / QR / Ask AI) |
| Click đồng hồ góc trên phải | Trượt mở **Notification & Widgets Center** |

## Dịch vụ System Services (tuỳ chọn)

`macosglass-agent` là một dịch vụ user nhỏ làm bảy việc:

* Báo cho Control Center khi camera, micro, ghi màn hình, ứng dụng chặn ngủ, vị trí hoặc Night Light thay đổi, nhờ đó Control Center không phải chạy script Python liên tục.
* Báo cho Control Center khi âm lượng, trạng thái tắt tiếng hoặc thiết bị phát thay đổi, và thực hiện các thao tác âm thanh.
* Đếm thùng rác cho Dock mỗi khi có thay đổi; chương trình của nó cũng liệt kê và mở ứng dụng, thư mục cho Dock.
* Hỏi menu của ứng dụng cho Top Bar, thay cho một tiến trình Python chạy thường trực trên mỗi màn hình.
* Chương trình của nó lấy thời tiết, thiết bị KDE Connect và giờ thế giới cho Notification Center, đổi giao diện sáng/tối và đồng bộ kính cho Control Center.
* Chương trình của nó chụp ảnh, đọc chữ và mã QR, sao chép và hỏi AI cho Visual Intelligence.
* Lưu [lịch sử thông báo](#lịch-sử-thông-báo) mà Notification Center hiển thị.

Khi không có dịch vụ, hoặc dịch vụ đã dừng hay không trả lời, các widget dùng script Python và Center hiện danh sách của chính Plasma. Không có dữ liệu nào nó đọc được rời khỏi máy, trừ hai trường hợp giống hệt khi không có dịch vụ: widget thời tiết hỏi wttr.in về địa điểm bạn đặt, và Ask AI gửi câu hỏi kèm chữ hoặc ảnh đến AI bạn đã chọn, khi bạn hỏi.

Cần Rust và `cargo` để build. `install-suite.sh` tự cài khi tìm thấy `cargo`.

```bash
./scripts/setup-agent.sh --install     # build và cài
./scripts/setup-agent.sh --status      # xem đã cài gì và trạng thái dịch vụ
systemctl --user stop macosglass-agent # dừng đến lần đăng nhập hoặc khởi động lại sau
./scripts/setup-agent.sh --uninstall   # dừng và gỡ dịch vụ; tin đã lưu vẫn còn
```

## Lịch sử thông báo

Khi `macosglass-agent` đang chạy, Notification Center giữ lại thông báo của bạn qua các lần đăng xuất và khởi động lại, trong 7 ngày nếu bạn không đổi, và nạp danh sách dài theo từng trang khi bạn cuộn.

**Trong Center**

* Tin nhắn được gom nhóm theo ứng dụng, mỗi lúc chỉ mở một nhóm. Center hiện tối đa 500 nhóm: các nhóm mới nhất và nhóm đang mở.
* Khi bạn đang cuộn xuống dưới, tin mới không làm danh sách xê dịch. Nút **↑ N new** đếm số tin mới và đưa bạn về đầu danh sách.
* **Clear All**, hoặc **×** trên một nhóm, xoá các tin đó và cho **Undo** trong tối đa 5 giây. **×** trên một tin riêng xoá ngay. Không có gì bị xoá trên iPhone.
* Thông báo mà bạn đóng hoặc bấm vào hành động của nó, hoặc ứng dụng tự rút lại, sẽ rời khỏi lịch sử, nếu lúc đó dịch vụ đang chạy. Thông báo chỉ hết thời gian hiện popup thì vẫn còn, và thông báo mà bạn đã mở liên kết cũng vậy.

**Lưu những gì, ở đâu**

* Tên ứng dụng và tên icon, tiêu đề (tối đa 512 ký tự), nội dung (tối đa 4.096) kèm địa chỉ của các liên kết trong đó, thời gian và mức khẩn cấp. Không lưu hình ảnh.
* **Dữ liệu không được mã hoá.** Nội dung, kể cả mã OTP, nằm trong `~/.local/share/macos-plasma-suite/history/` (hoặc dưới `$XDG_DATA_HOME` nếu bạn có đặt), tài khoản của bạn đọc được. Ai đọc được file của bạn, bản sao lưu hoặc snapshot của đĩa thì đọc được nội dung đó.
* Không lưu: ứng dụng đã tắt "Show in history" trong phần cài đặt thông báo của Plasma, và thông báo mà ứng dụng đánh dấu là tạm thời. Tắt một ứng dụng không xoá những gì đã lưu, và nếu không đọc được cài đặt của Plasma lúc dịch vụ khởi động thì không ứng dụng nào bị loại ra. Tin đã chờ sẵn trên iPhone lúc nó kết nối không bao giờ vào lịch sử.
* Tin cũ hơn số ngày lưu sẽ bị xoá, và chỉ giữ tối đa 5.000 tin. Tin bạn dọn được ẩn ngay và bị xoá vài giây sau khi nút **Undo** biến mất. Mục đã xoá bị ghi đè trong cơ sở dữ liệu, thường trong vòng nửa phút; các bản sao do hệ thống file tạo ra (snapshot, sao lưu, bản thân ổ SSD) nằm ngoài tầm kiểm soát.
* Cơ sở dữ liệu bị hỏng được để riêng thành `history.db.broken` và bị xoá sau 7 ngày.

**Đổi số ngày, hoặc tắt**

Trong phần cài đặt của widget, vào **General → Notification History → Days to keep** (0 đến 30), rồi bấm **Apply**.

* **0** tắt lịch sử và xoá các tin đã lưu. Center lại hiện danh sách của Plasma.
* Bật lại thì lịch sử bắt đầu từ trống. Sau đó Center thêm vào những gì Plasma còn giữ và chưa quá hạn, nên các thông báo đó xuất hiện lại. Tin đến trong lúc dịch vụ không chạy cũng được bù theo cách này.
* Khi dịch vụ đã dừng hoặc đã gỡ, tin đã lưu vẫn nằm trên đĩa và không tự hết hạn. `./scripts/setup-agent.sh --uninstall` cho biết thư mục để bạn xoá.

**Khi không có dịch vụ**, Center hoạt động như trước, dùng danh sách của Plasma: tối đa 1.000 thông báo, mất khi đăng xuất. Center cũng quay về danh sách đó khi không ghi được lịch sử, ví dụ khi đĩa đầy.

**Nút mở liên kết**

* Tin có địa chỉ `http://` hoặc `https://` sẽ có nút **Open link · example.com** cho mỗi địa chỉ khác nhau, tối đa ba nút. Nút ghi đúng tên máy chủ thật, và không gì được mở cho đến khi bạn bấm; khi đó trình duyệt nhận toàn bộ địa chỉ. Địa chỉ có kèm tên người dùng (`https://bank.com@evil.example`) không có nút.
* Tin iPhone từ Messenger, Facebook, Zalo, WhatsApp, Telegram, Gmail, Instagram, X, Discord và Slack còn có thêm nút **Open …** trong phần **Details**. Nút này mở bản web của ứng dụng, không mở đúng cuộc trò chuyện.
* iPhone chỉ gửi phần đầu của tin dài, nên địa chỉ ở gần cuối có thể bị thiếu hoặc không đầy đủ. Nội dung như vậy kết thúc bằng "…", và địa chỉ bị cắt cụt ở đó không có nút.

## Benchmark & dung lượng cài đặt

Đo ngày 22/12/2026 trên Plasma 6.7.6, Fedora 43 (Ryzen AI 9 365, Radeon 880M, RAM 27 GB). Kết quả trên máy bạn sẽ khác tuỳ phần cứng, số màn hình và các widget khác.

### Dung lượng cài đặt

| Thành phần                                        |  Dung lượng |      Số file |
| ------------------------------------------------- | ----------: | -----------: |
| 6 widget + `dock-pin-bridge`                      |      1,6 MB |          160 |
| Dịch vụ Phone Continuity                          |      0,2 MB |           10 |
| **Chỉ cài widget (`--skip-theme`)**               | **~1,8 MB** |     **~170** |
| Icon MacTahoe + con trỏ                           |       74 MB |       20.950 |
| Font chữ                                          |       50 MB |           25 |
| Theme GTK                                         |        9 MB |        3.460 |
| Hình nền Tahoe                                    |        9 MB |            5 |
| Kvantum, Plasma, Aurorae, KWin và bảng màu        |        8 MB |         ~415 |
| **Toàn bộ suite kèm theme**                       | **~152 MB** |  **~25.000** |
| `macosglass-agent`, tuỳ chọn, không tính vào tổng |     13,5 MB |            1 |

* Bộ icon gồm hàng nghìn file rất nhỏ, nên toàn bộ suite chiếm khoảng **320 MB dung lượng đĩa thực tế** trên Btrfs.
* Clone rút gọn (`git clone --depth 1`) tải khoảng 87 MB và chiếm 187 MB trên đĩa.
* Chưa tính các gói cài thêm bằng `--with-packages` hoặc `--with-boot-themes`.

### Mức tiêu thụ khi để yên

Đo `plasmashell` trên hai màn hình ảo, lấy trung vị của 3 lần khởi động nguội. "Plasma gốc" gồm Kickoff, System Tray, Digital Clock và dock Task Manager; "Suite" gồm cả 6 widget trên hai màn hình, riêng Dock ở một màn hình.

| Desktop để yên                               | Plasma gốc |  Suite | Chênh lệch |
| -------------------------------------------- | ---------: | -----: | ---------: |
| Bộ nhớ (riêng + swap)                        |     308 MB | 357 MB |     +49 MB |
| CPU của `plasmashell`, tính trên 1 nhân      |      0,2 % |  0,7 % |     +0,5 % |
| Tiến trình kiểm tra nền, tính trên 1 nhân    |        0 % |  6,2 % |     +6,2 % |
| Lần khựng giao diện dài nhất (đo 30 s, mỗi 10 ms) |  không |  không |          — |

### Tốc độ mở cửa sổ

Thời gian từ lúc gọi mở đến khi KWin hiện cửa sổ, chưa tính hiệu ứng mở (mỗi loại mở 21 lần).

| Cửa sổ                          | Lần đầu | Các lần sau (trung vị) | Lần sau chậm nhất |
| ------------------------------- | ------: | ---------------------: | ----------------: |
| Popup Dynamic Island            |   38 ms |                   4 ms |              9 ms |
| Notification & Widgets Center   |   24 ms |                   4 ms |              6 ms |
| App Grid Launcher               |   18 ms |                   6 ms |              8 ms |
| Lớp phủ Visual Intelligence\*  |   55 ms |                  16 ms |             17 ms |

\* Chưa tính thời gian KWin chụp màn hình.

### Chạy lâu trên desktop thật

Đo trên một máy dùng hằng ngày, hai màn hình và có cài thêm widget khác, nên tổng bộ nhớ cao hơn bảng để yên.

| `plasmashell`       | Trước bản sửa lỗi chạy lâu       | Sau bản sửa (mới hơn v1.2.0)                             |
| ------------------- | -------------------------------- | -------------------------------------------------------- |
| Khựng giao diện     | tới 1,4 s sau 9,5 giờ            | không lần nào ≥ 20 ms trong các mẫu 30 s lúc 1, 2 và 4 giờ |
| Bộ nhớ              | tăng khoảng 800 MB trong 9,5 giờ | 306 MB lúc 1 phút, 484 MB lúc 50 phút, 507 MB lúc 4 giờ  |

Chưa đo quá 4 giờ với bản sửa này.

Tự đo lại phần để yên và tốc độ mở trong phiên cô lập, không đụng tới desktop đang dùng (khoảng 8 phút, cần `bwrap`):

```bash
SAMPLE=30 ./tests/bench/measure.sh
```

### Lịch sử thông báo

Đo ngày 24/12/2026 trong phiên cô lập với hai màn hình ảo, trên máy nói trên. Mỗi số về độ khựng và thời gian mở là kết quả **xấu nhất** trong ba vòng. Các vòng của `main` chạy ban đêm khi tải trung bình từ 2 đến 8, các vòng có lịch sử chạy buổi sáng khi tải từ 1 đến 4, nên chênh lệch nhỏ có thể chỉ là nhiễu. Ba dòng về desktop để yên và cửa sổ lấy từ `measure.sh`, đọc như các bảng ở trên. Hai dòng về agent là một lần chạy trên bus riêng, bộ nhớ thường trú. Dòng 100 / 5.000 tin so trung vị của 15 phiên mỗi bên; từng phiên dao động từ 302 đến 317 MB. Dấu gạch: `main` không có gì để đo ở mục đó. Trên máy đang bận việc khác, giao diện khựng lâu hơn.

| `plasmashell`                                                  | Trước (`main`) | Có lịch sử | Giới hạn |
| -------------------------------------------------------------- | -------------: | ---------: | -------: |
| Số tin giữ lại trong 2.000 tin đến trong 60 giây               |          1.000 |      2.000 |   tất cả |
| Lần khựng dài nhất trong phút đó, Center đóng                  |         139 ms |      16 ms |   100 ms |
| Lần khựng dài nhất trong phút đó, Center mở                    |         217 ms |      32 ms |   100 ms |
| Lần khựng dài nhất, "Clear All" với 1.000 tin                  |         159 ms |      72 ms |   100 ms |
| Mở lần đầu khi đã lưu 5.000 tin, đến lúc danh sách được vẽ     |              — |      36 ms |    50 ms |
| Mở một nhóm 5.000 tin                                          |              — |      28 ms |   100 ms |
| Lần khựng dài nhất khi cuộn hết 5.000 tin đó rồi cuộn về       |              — |      21 ms |    50 ms |
| Số tin giữ trong bộ nhớ khi cuộn                               |              — |        150 |      150 |
| Bộ nhớ tăng khi cuộn hết 5.000 tin lần thứ hai                 |              — |     0,5 MB |     1 MB |
| Bộ nhớ `plasmashell` sau khi cuộn hết 100 / 5.000 tin          |              — | 310 / 309 MB |    +5 MB |
| Bộ nhớ tăng trong 50 lần cuối của 100 lần mở                   |              — |     0,2 MB |     1 MB |
| Bộ nhớ của desktop để yên khi có suite                         |         356 MB |     360 MB |        — |
| Cửa sổ Center hiện ra, chưa có tin: lần mở đầu                 |          42 ms |      32 ms |        — |
| Như trên, các lần mở sau: trung vị / chậm nhất                 |      7 / 13 ms |   7 / 8 ms |        — |
| `macosglass-agent` sau 50.000 thông báo: lúc nghỉ / đỉnh       |              — | 12 / 18 MB |    30 MB |
| Dung lượng lịch sử đã lưu sau 50.000 thông báo                 |              — |     7,6 MB |    10 MB |

Tự đo lại, không đụng tới desktop đang dùng (khoảng 15 phút, cần `cargo` và `bwrap`):

```bash
cargo build --release --locked --manifest-path agent/Cargo.toml
./tests/bench/test_history.sh
./tests/bench/measure.sh --agent   # ba dòng desktop để yên và mở cửa sổ
python3 tests/agent/soak.py agent/target/release/macosglass-agent --history   # hai dòng về agent
```

### Âm thanh, thùng rác và danh sách ứng dụng khi có agent

Đo ngày 24/12/2026 trên máy nói trên. Cột "Python" là cách widget làm khi không có agent. Thời gian là trung vị / chậm nhất của 20 lần chạy, chỉ tính script hoặc lệnh gọi, chưa tính phần vẽ. Âm lượng đo trên một PipeWire riêng; danh sách ứng dụng (125 ứng dụng) và thùng rác đọc trên desktop thật.

| Thao tác                                                 |     Python |     Agent | Giới hạn |
| -------------------------------------------------------- | ---------: | --------: | -------: |
| Đặt âm lượng và đọc trạng thái mới                       | 48 / 87 ms | 25 / 27 ms |        — |
| Đọc lại danh sách ứng dụng                               | 65 / 75 ms | 14 / 19 ms |        — |
| Đếm thùng rác                                            | 52 / 85 ms |  1 / 2 ms |        — |
| Số script Dock chạy trong 40 s để yên                    |          3 |         0 |        0 |
| Số script và lệnh âm thanh Control Center chạy trong 40 s khi đóng, để yên | 0 | 0 | 0 |
| Thay đổi trong thùng rác hiện ra sau                     | tới 15 s   | dưới 1 s  |      1 s |
| Lần khựng dài nhất khi agent làm việc, bị tắt, bị treo hoặc khởi động lại 10 lần | — | 15 ms | 50 ms |
| Bộ nhớ agent tăng sau 5.000 lần đổi âm lượng và 20.000 thay đổi trong thùng rác | — | 0 MB | 1 MB |

CPU của `plasmashell` khi để yên không đổi; phần tốt hơn là thay đổi hiện ra sớm hơn và thao tác xong nhanh hơn.

Tự đo lại trong sandbox có máy chủ âm thanh riêng, không đụng tới desktop đang dùng (khoảng 5 phút, cần `cargo`, `bwrap` và PipeWire):

```bash
cargo build --release --locked --manifest-path agent/Cargo.toml
./tests/bench/test_r2.sh "$PWD/agent/target/release/macosglass-agent"
python3 tests/agent/audio_parity.py agent/target/release/macosglass-agent              # trạng thái giống Python
python3 tests/agent/audio_parity.py agent/target/release/macosglass-agent --time       # dòng âm lượng
python3 tests/agent/audio_parity.py agent/target/release/macosglass-agent --soak 5000  # dòng bộ nhớ
```

### Menu, widget và giao diện khi có agent

Đo ngày 24/12/2026 trên máy nói trên. Cột "Python" là cách widget làm khi không có agent. Thời gian là trung vị / chậm nhất của 20 lần, chỉ tính câu hỏi hoặc script, chưa tính phần vẽ. Menu là của một ứng dụng thử có 500 mục trên bus riêng; các dòng còn lại đọc desktop thật và không thay đổi gì. Dòng về Top Bar và cú click đo trong phiên cô lập với hai màn hình ảo và KWrite.

| Thao tác                                                 |       Python |       Agent | Giới hạn |
| -------------------------------------------------------- | -----------: | ----------: | -------: |
| Tiến trình Python thường trực cho hai Top Bar            |            2 |           0 |        0 |
| Bộ nhớ riêng của chúng; agent tăng thêm                  |        37 MB | dưới 0,1 MB |        — |
| Thanh menu của một ứng dụng                              | 1,7 / 2,8 ms | 0,4 / 1,0 ms |        — |
| Menu có 100 mục                                          | 7,9 / 9,2 ms | 1,0 / 1,7 ms |        — |
| Tìm trong 500 mục                                        | 14 / 17 ms   | 1,1 / 1,7 ms |        — |
| Tệp mở gần đây                                           | 113 / 196 ms | 1,7 / 2,4 ms |        — |
| Giờ thế giới                                             | 47 / 59 ms   | 0,8 / 1,4 ms |        — |
| Thiết bị KDE Connect                                     | 54 / 109 ms  | 1,8 / 2,4 ms |        — |
| Giao diện: đọc trạng thái                                | 55 / 106 ms  | 1,1 / 2,3 ms |        — |
| Kính: tính giao diện cho mọi widget, không áp dụng       | 45 / 60 ms   | 4,5 / 5,3 ms |        — |
| Script Python do ba widget khởi chạy trong 60 giây để yên | —           |           0 |        0 |
| Một cú click vào mục menu đến ứng dụng                   |      một lần |     một lần |  một lần |
| Bộ nhớ agent tăng sau 20.000 câu hỏi menu và 1.000 lần thanh menu xuất hiện rồi biến mất | — | 0 MB | 1 MB |

Các dòng về menu so với tiến trình Python thường trực. Khi tiến trình đó chưa sẵn sàng, mỗi câu hỏi phải khởi chạy một Python riêng, mất từ 110 đến 160 ms.

Chạy lại mà không thay đổi desktop (khoảng 5 phút, cần `cargo` và `bwrap`; `OLD_AGENT` là `macosglass-agent` build từ commit `d7742c8`):

```bash
cargo build --release --locked --manifest-path agent/Cargo.toml
./tests/bench/test_r3.sh "$PWD/agent/target/release/macosglass-agent" "$OLD_AGENT"   # các dòng Top Bar và cú click
python3 tests/agent/menu_bench.py agent/target/release/macosglass-agent                # các dòng về menu
python3 tests/agent/menu_bench.py agent/target/release/macosglass-agent --soak 20000   # dòng bộ nhớ
python3 tests/agent/r3_parity.py agent/target/release/macosglass-agent                 # câu trả lời giống Python, chỉ đọc
python3 tests/agent/r3_parity.py agent/target/release/macosglass-agent --time          # các dòng còn lại
```

### Visual Intelligence khi có agent

Đo ngày 24/12/2026 trên máy nói trên, với ảnh vẽ riêng cho bài đo và dữ liệu chữ tiếng Anh. Thời gian và bộ nhớ cao nhất là trung vị của 5 lần chạy riêng script. Dòng cuối đo trong phiên cô lập với hai màn hình ảo (1920 × 1080): từ lúc bấm đến khi có chữ của nửa trên màn hình, lần lượt cho màn hình thứ nhất / thứ hai, mỗi màn hình một lần, dùng chương trình giả thay cho Spectacle. Lúc đo, máy đang bận các chương trình khác (load average từ 4 đến 8), nên chỉ nên so hai cột với nhau; khi máy rảnh, một bản build trước đó đọc màn hình nền tối trong 0,73 s, Python trong 1,30 s.

| Thao tác                                         |          Python |            Agent |
| ------------------------------------------------ | --------------: | ---------------: |
| Danh sách ngôn ngữ OCR, mỗi lần khởi động        | 0,13 s / 34 MB  | dưới 0,01 s / 5 MB |
| Đọc một ảnh nhỏ                                  | 0,66 s / 61 MB  | 0,30 s / 40 MB   |
| Đọc cả màn hình nền tối                          | 2,07 s / 96 MB  | 1,29 s / 75 MB   |
| Đọc cả màn hình có mã QR                         | 1,60 s / 93 MB  | 1,53 s / 79 MB   |
| Sao chép một đoạn chữ                            | 0,12 s / 34 MB  | dưới 0,01 s / 5 MB |
| Script Python khởi chạy cho hai lần mở widget và hai lần đọc | 8 | 0        |
| Từ lúc bấm đến khi có chữ                        | 1,19 / 1,26 s   | 0,62 / 0,40 s    |

Phần lớn thời gian còn lại là của chính Tesseract, cả hai cách đều dùng nó. 300 lần đọc trong một tiến trình không làm tăng bộ nhớ sau 50 lần đầu (giới hạn: 2 MB).

Chạy lại mà không thay đổi desktop (khoảng 2 phút, cần `cargo`, `bwrap` và Pillow; `OLD_AGENT` là `macosglass-agent` build từ commit `1bf3959`):

```bash
cargo build --release --locked --manifest-path agent/Cargo.toml
python3 tests/agent/r4_parity.py agent/target/release/macosglass-agent                 # câu trả lời giống Python
python3 tests/agent/r4_parity.py agent/target/release/macosglass-agent --time          # thời gian và bộ nhớ
./tests/bench/test_r4.sh "$PWD/agent/target/release/macosglass-agent" "$OLD_AGENT"   # số script khởi chạy, từ lúc bấm đến khi có chữ
cargo test --release --locked --manifest-path agent/Cargo.toml --test vision_leak      # 300 lần đọc
```

### Kết nối iPhone

Đo ngày 2026-12-25 trên máy ở trên, với một iPhone và BlueZ 5.88.

| Bước | Trước | Bây giờ |
| --- | ---: | ---: |
| Yêu cầu lấy nội dung tin được iPhone trả lời sau khi khởi động lại | không lần nào, trong 6 lần nối | tất cả |
| Khởi động lại dịch vụ Bluetooth, đến khi thông báo chạy lại | không bao giờ | 2 giây |
| Tin cũ hiện lại như tin mới khi iPhone nối lại | 34 trên 101 | 0 (dịch vụ nhớ tin nào đã hiện) |
| Chi phí của dịch vụ mỗi lần Bluetooth khởi động | — | 0,05 giây CPU, 9 MB trong chưa tới 1 giây, sau đó không còn tiến trình nào |

Các bài thử không cần Bluetooth hay quyền root (dưới 30 giây):

```bash
python3 -B -m unittest continuity.tests.test_iphone_le continuity.tests.test_shown_messages continuity.tests.test_continuity continuity.tests.test_ancs_recovery
./tests/continuity/test_iphone_le.sh
```

## Kiểm thử an toàn trong Sandbox (không đụng desktop thật)

### Cấp 1 — Xem nhanh từng widget (`plasmawindowed` cô lập)

```bash
./scripts/preview.sh topbar
```

### Cấp 2 — Full Nested KDE Plasma Desktop trong 1 cửa sổ

Khởi chạy một phiên `kwin_wayland` + `plasmashell` riêng (D-Bus riêng, `HOME`/`XDG_*` trong `.sandbox/tier2/`, bật sẵn KWin Blur và dry-run cho các nút nguồn):

```bash
./scripts/sandbox-desktop.sh --with-app
```

Các tuỳ chọn hữu ích:

* `--width 1440 --height 900`: chỉnh kích thước cửa sổ sandbox.
* `--with-app`: tự mở thêm Konsole bên trong sandbox để test Active App Name & App Menu.
* `--bwrap`: bọc thêm Linux mount namespace qua `bwrap` để ẩn `$HOME` thật.
* `--light`: chạy sandbox ở chế độ Light (mặc định: Dark).
* `--reset`: xoá trạng thái `.sandbox/tier2/` để boot lại layout sạch.

## Tuỳ chỉnh độ trong suốt Liquid Glass (kiểu CSS `opacity`)

Trong **Configure macOS Liquid Glass Top Bar → General → Liquid Glass** (hoặc chỉnh đồng bộ qua Control Center / `sync-glass.sh`):

* **Apply Liquid Glass transparency to parent Top Panel**: thay lớp nền đục của Top Panel bằng lớp kính trong suốt (giữ nguyên KWin Blur).
* **Glass tint mode**: `Auto (Follow Theme)`, `Clear Neutral`, `Dark Smoked`, `Light Frosted`.
* **Top Panel opacity (%)** (`0–70%`) và **Dropdown menu opacity (%)** (`10–80%`).
* **Specular intensity**: `Subtle` / `Balanced` / `Vivid` điều chỉnh độ sáng viền kính và hiệu ứng sheen.

## Cấu trúc Monorepo

```text
macos-plasma-suite/
├── README.md                       # Tài liệu tiếng Anh (chính)
├── README.vi.md                    # Tài liệu tiếng Việt
├── CONTRIBUTING.md                 # Quy trình sandbox, chuẩn QML Plasma 6 và PR
├── CHANGELOG.md                    # Nhật ký phiên bản theo chuẩn Keep a Changelog
├── LICENSE                         # Giấy phép MIT
├── .github/                        # GitHub Issue Forms (YAML) & Pull Request template
├── shared/                         # Design tokens & Liquid Glass QML components dùng chung
├── continuity/                     # Daemon user-space Phone Continuity (iPhone BLE ANCS + Android KDE Connect + trang /setup)
├── island-ai/                      # Bản xem trước Island AI (Go + QML), tùy chọn, bật bằng script riêng
├── public/
│   └── plasma6macos-plasma-theme.zip  # Bộ MacSequoia Color Schemes, Aurorae & Plasma styles đóng gói sẵn
├── plasmoids/
│   ├── topbar/                     # [A] com.macosglass.topbar (v1.2.0)
│   ├── controlcenter/              # [B] com.macosglass.controlcenter (v1.2.0)
│   ├── dock/                       # [C] com.macosglass.dock (v1.2.0)
│   ├── island/                     # [D] com.macosglass.island (v1.2.0)
│   ├── notifications/              # [E] com.macosglass.notifications (v1.2.0)
│   ├── visualintelligence/         # [F] com.macosglass.visualintelligence (v1.2.0)
│   └── dock-pin-bridge/            # Bridge ẩn đồng bộ Pin to Task Manager cho Dock (v1.2.0)
├── scripts/
│   ├── setup-all.sh                # Cài trọn bộ chỉ 1 lệnh (gói hệ thống, theme, 6 widget + Lịch Âm, agent, continuity, Island AI)
│   ├── install-suite.sh            # Giao diện, 6 widget, panel, phím tắt và dịch vụ tùy chọn
│   ├── setup-island-ai.sh          # Bật, cập nhật, kiểm tra hoặc gỡ tab AI
│   ├── setup-iphone-le.sh          # Dịch vụ hệ thống (sudo) giữ iPhone đã ghép đôi ở Bluetooth LE để nhận được thông báo
│   ├── setup-continuity.sh         # Cài/quản lý dịch vụ macos-continuity.service (iPhone ANCS + Android KDE Connect) & in QR
│   ├── setup-macos-theme.sh        # Cài Colors, Style, Icons, Cursors, Fonts & Wallpaper macOS (user-space)
│   ├── switch-theme.sh             # CLI chuyển Dark <-> Light trực tiếp không làm lệch Dock
│   ├── install.sh                  # Cài/cập nhật từng widget vào ~/.local/share/plasma/plasmoids
│   ├── uninstall.sh                # Gỡ widget khỏi ~/.local/share/plasma/plasmoids
│   ├── apply-topbar-layout.sh      # Đồng bộ bố cục Top Panel Left / Middle / Right
│   ├── apply-dock-layout.sh        # Cấu hình Bottom Floating Dock, launchers và phím Meta
│   ├── sync-glass.sh               # Đồng bộ độ mờ/kính Liquid Glass cho cả 6 widget cùng lúc
│   ├── sync-shared.sh              # Đồng bộ shared/ vào từng widget
│   ├── visual-intelligence.sh      # Launcher & CLI cho Visual Intelligence (Shift+Meta+Space)
│   ├── fix-dolphin-background.sh   # Giữ nền đục cho cửa sổ Dolphin khi dùng theme Darkly/Kvantum
│   ├── preview.sh                  # Sandbox Cấp 1 (plasmawindowed cô lập)
│   └── sandbox-desktop.sh          # Sandbox Cấp 2 (nested kwin_wayland + plasmashell)
├── tests/
│   ├── bench/                      # Phiên Plasma cô lập hai màn hình: test vị trí cửa sổ & benchmark
│   └── qml/                        # Unit test QML
└── docs/
    ├── media/                      # Ảnh preview Dark/Light & Animated WebP minh hoạ tính năng
    ├── island-ai/                  # Các trang về Island AI (bản xem trước, tùy chọn)
    └── specs/                      # Tài liệu thiết kế
```

## Cài đặt thủ công từng thành phần

```bash
# Cài hoặc cập nhật từng widget (topbar, controlcenter, dock, island, notifications, visualintelligence, all)
./scripts/install.sh topbar
./scripts/install.sh all

# Bố trí Top Panel 3 vùng: Left (TopBar) / Middle (Island) / Right (Visual Intelligence + Tray + Control Center + Notifications)
./scripts/apply-topbar-layout.sh --mode 3zone --ensure-topbar --ensure-island --ensure-visualintelligence --ensure-controlcenter --ensure-notifications --replace-clock --dry-run
./scripts/apply-topbar-layout.sh --mode 3zone --ensure-topbar --ensure-island --ensure-visualintelligence --ensure-controlcenter --ensure-notifications --replace-clock --restart

# Đồng bộ độ mờ kính Liquid Glass cho cả 6 widget
./scripts/sync-glass.sh --level 45 --tint auto

# Chuyển Bottom Dock và import launchers đang ghim
./scripts/apply-dock-layout.sh --dry-run
./scripts/apply-dock-layout.sh --restart

# Khôi phục hoặc gỡ cài đặt
./scripts/apply-topbar-layout.sh --restore --restart
./scripts/uninstall.sh all
```

## Đóng góp & Giấy phép

* Hoan nghênh mọi đóng góp — xem hướng dẫn tại [CONTRIBUTING.md](CONTRIBUTING.md) và lịch sử thay đổi tại [CHANGELOG.md](CHANGELOG.md).
* Dự án được phát hành theo giấy phép **MIT** — xem chi tiết trong [LICENSE](LICENSE).

## Lịch sử sao trên GitHub

<a href="https://www.star-history.com/#mthang1801/macos-plasma-suite&amp;Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=mthang1801/macos-plasma-suite&amp;type=Date&amp;theme=dark">
    <img src="https://api.star-history.com/svg?repos=mthang1801/macos-plasma-suite&amp;type=Date" alt="Số sao trên GitHub của mthang1801/macos-plasma-suite theo thời gian">
  </picture>
</a>
