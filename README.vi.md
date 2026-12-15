<div align="center">

# macOS Liquid Glass Plasma Suite

**Bộ widget phong cách Liquid Glass macOS Sequoia / Tahoe / 27 cho KDE Plasma 6 (Wayland)** — chạy hoàn toàn ở **user-space** bằng thuần QML/JS, kính mờ KWin Blur thích ứng sáng/tối, chuyển Dark/Light trực tiếp an toàn cho Dock và không can thiệp file hệ điều hành.

[English](README.md) · **Tiếng Việt**

[![Release](https://img.shields.io/badge/release-v1.2.0-0A84FF?style=for-the-badge)](https://github.com/mthang1801/macos-plasma-suite/releases/tag/v1.2.0)
[![KDE Plasma](https://img.shields.io/badge/KDE%20Plasma-6%20(Wayland)-1d99f3?style=for-the-badge&logo=kde)](https://kde.org/plasma-desktop/)
[![License: MIT](https://img.shields.io/badge/license-MIT-30D158?style=for-the-badge)](LICENSE)
[![Widgets](https://img.shields.io/badge/widgets-6%20Plasmoids-BF5AF2?style=for-the-badge)](#cấu-trúc-monorepo)
[![User Space](https://img.shields.io/badge/install-100%25%20User--Space-FF9F0A?style=for-the-badge)](#cài-đặt-nhanh-toàn-bộ-suite-1-lệnh--khuyến-nghị)

</div>

---

## Giới thiệu

**macOS Liquid Glass Plasma Suite** mang trải nghiệm màn hình Liquid Glass đồng nhất lên **KDE Plasma 6 Wayland**: Top Menu Bar tích hợp Global Menu lai, Control Center kiểu Tahoe có System Services và nút chuyển Dark/Light trực tiếp, Floating Dock phóng to mượt gắn phím `Meta` mở App Grid Launcher, Dynamic Island nở nguyên khối kiểu macOS 27 kèm **Phone Continuity (iPhone BLE ANCS + Android KDE Connect)**, Notification & Widgets Center trượt cạnh phải và Visual Intelligence (`Shift+Meta+Space`) OCR/quét QR cục bộ.

Toàn bộ widget, helper và cấu hình theme chạy ở **user-space** (`~/.local/share/`, `~/.config/`) kèm sao lưu tự động và khôi phục nguyên trạng chỉ với 1 lệnh.

## Giao diện Dark & Light Mode

Hỗ trợ chuyển đổi trực tiếp giữa **Dark** và **Light** (`MacSequoia-Dark` / `MacSequoia-Light`, bề mặt KWin Blur, viền cửa sổ Aurorae, GTK 3/4, Dolphin và cả 6 widget Liquid Glass) ngay trên Control Center hoặc dòng lệnh mà **không** làm hỏng icon hay bố cục Floating Dock.

| Dark Mode (Liquid Glass Tối) | Light Mode (Liquid Glass Sáng mờ) |
|---|---|
| ![macOS Liquid Glass Plasma Suite Dark Mode](docs/media/preview-dark.png) | ![macOS Liquid Glass Plasma Suite Light Mode](docs/media/preview-light.png) |

![Demo chuyển đổi Dark và Light Mode trực tiếp](docs/media/demo-theme-switch.webp)

## Demo tính năng

### Tổng quan toàn Suite (Widgets A → F · App Grid)

![Tổng quan macOS Liquid Glass Plasma Suite](docs/media/demo-overview.webp)

### 1. Liquid Glass Top Bar & Global Menu (`com.macosglass.topbar`)

Tích hợp Logo Menu, tên ứng dụng đang focus theo từng màn hình và Global Menu (`File / Edit / View / Window / Help`) hỗ trợ cả app xuất DBusMenu (qua bridge HTTP `org.kde.kappmenuview` kèm submenu & tìm kiếm Help) lẫn app không xuất DBusMenu trên nền kính KWin Blur không viền dưới.

![Top Bar & Global Menu](docs/media/demo-topbar.webp)

### 2. Tahoe Control Center, System Services & Dark/Light (`com.macosglass.controlcenter`)

Bố cục bong bóng nổi macOS 26 Tahoe với **System Services** (phát hiện tiến trình đang dùng camera/mic/quay màn hình), thanh trượt Display/Audio, thanh trượt **Liquid Glass** đồng bộ toàn Suite, thẻ **Now Playing** bấm mở đúng app, **Focus (DND)** và nút **Dark / Light** đặt ngay cạnh Bluetooth.

![Tahoe Control Center & System Services](docs/media/demo-controlcenter.webp)

### 3. Floating Dock, App Grid Launcher (`Meta`) & PipeWire Window Switcher (`com.macosglass.dock`)

Phóng to parabolic mượt theo con trỏ, hover bounce đàn hồi, tooltip Liquid Glass nổi, preview cửa sổ trực tiếp qua PipeWire, chuyển qua lại giữa nhiều cửa sổ cùng app, mở/focus Dolphin đúng tab `Downloads`/`Trash`, ghim ứng dụng qua `dock-pin-bridge` hoặc kéo-thả, cùng **Liquid Glass App Grid Launcher Center** tích hợp sẵn (nhấn phím `Meta` hoặc click Launchpad).

![Floating Dock & PipeWire Window Switcher](docs/media/demo-dock.webp)

![Liquid Glass App Grid Launcher Center](docs/media/demo-appgrid.webp)

### 4. Dynamic Island & Phone Continuity (`com.macosglass.island` + `continuity/`)

Biến cụm giữa Top Bar thành **Dynamic Island** kiểu macOS 27 với hiệu ứng nở nguyên khối (`LayerShell` Monolithic Morph): **Now Playing** kèm equalizer, thanh âm lượng trực tiếp, **bấm vào tên app / tiêu đề / ảnh bìa để focus đúng cửa sổ app đang phát** (`Raise()` + `TaskManager`) và **pill mở nhanh link trang web** (`xesam:url`), **Phone Continuity** đồng bộ cả **iPhone** (Bluetooth LE **ANCS** chạy ngầm: thông báo Zalo/Telegram/SMS, tách mã **OTP 1 chạm**, cuộc gọi đến `Accept`/`Decline`, pin và Clipboard 2 chiều không cần app thứ 3 qua trang web `/setup` hoặc Apple Shortcuts / Chạm mặt sau) lẫn **Android** (qua D-Bus **KDE Connect**: clipboard 2 chiều tự động 100%, thông báo + tách **OTP**, **Trả lời nhanh / Xoá**, cuộc gọi đến **Mute**, pin/sạc và **Ring tìm máy**), **Live Activities v2** (tiến trình copy/tải, thiết bị Bluetooth & pin/sạc), **Privacy Live Badge**, **Pomodoro Timer** và **File Drop Shelf** kéo thả.

![macOS 27 Dynamic Island Monolithic Morph](docs/media/demo-island.webp)

### 5. Notification & Widgets Center (`com.macosglass.notifications`)

Pill ngày/giờ góc phải Top Bar kèm trạng thái Focus và badge thông báo chưa đọc; click vào (hoặc dùng phím tắt) để trượt mở **Notification & Widgets Center** Liquid Glass từ cạnh phải với thông báo gom nhóm, nút **Focus (DND)**, **Lịch tháng tương tác**, **Thời tiết**, **Pin & Thiết bị Bluetooth/KDE Connect**, và **World Clock**.

![Notification & Widgets Center Drawer](docs/media/demo-notifications.webp)

### 6. Visual Intelligence (`com.macosglass.visualintelligence` — `Shift+Meta+Space`)

Lớp phủ Liquid Glass đóng băng màn hình toàn cảnh khi nhấn `Shift+Meta+Space` hoặc click biểu tượng Lens trên Top Bar: khoanh vùng màn hình để chạy **OCR cục bộ** (`libtesseract`), **quét mã QR/Wi-Fi/URL**, tách nhanh **Email / SĐT / Link / Mã màu `#RRGGBB`** và tuỳ chọn **Ask AI**.

![Visual Intelligence Screen OCR & QR Overlay](docs/media/demo-visualintelligence.webp)

## Cài đặt nhanh toàn bộ Suite (1 lệnh — khuyến nghị)

Script [`scripts/install-suite.sh`](scripts/install-suite.sh) tự động backup cấu hình hiện tại (cả theme lẫn panel), chạy [`scripts/setup-macos-theme.sh`](scripts/setup-macos-theme.sh) ở user-space để thiết lập **Colors (`MacSequoia`)**, **Application Style (`Darkly`/`Kvantum`)**, **Plasma Style**, **Aurorae Window Decorations**, **Icons (`MacTahoe`)**, **Pointers**, **Fonts (`SF Pro Display`)** & **Wallpaper (`Plasma-Tahoe`)**, sau đó cài cả 6 widget + `dock-pin-bridge`, cấu hình Top Panel 3 vùng + Floating Dock, đồng bộ Liquid Glass, bật dịch vụ **Phone Continuity** (`macos-continuity.service`) và gán phím tắt mặc định:

```bash
# 1. Xem trước kế hoạch cài đặt (không sửa file nào)
./scripts/install-suite.sh --dry-run

# 2. Cài đặt Theme macOS + toàn bộ Suite 6 widget + Phone Continuity và reload plasmashell
./scripts/install-suite.sh --restart

# Tuỳ chọn: hiện mã QR ghép nối iPhone / kiểm tra trạng thái Phone Continuity
./scripts/setup-continuity.sh --qr
./scripts/setup-continuity.sh --status

# Hoặc chỉ cài bộ theme/Colors/Style/Icons/Cursors macOS độc lập:
./scripts/setup-macos-theme.sh --mode dark --style auto
```

Chuyển nhanh Dark ↔ Light bằng dòng lệnh (giữ nguyên Dock và bố cục panel):

```bash
./scripts/switch-theme.sh toggle   # hoặc: dark | light | status
```

Các tuỳ chọn thường dùng của `install-suite.sh`:

- `--skip-theme`: bỏ qua bước thiết lập theme macOS, chỉ cài widget & bố cục panel.
- `--theme-mode dark|light` và `--theme-style auto|darkly|kvantum|breeze`: chọn giao diện sáng/tối và Application Style Qt/KDE.
- `--topbar-height 34 --topbar-bg` / `--transparent-topbar`: chỉnh chiều cao và kiểu nền Top Bar (mặc định trong suốt không viền chuẩn Tahoe).
- `--glass-level 35 --tint auto`: chọn mức độ mờ kính (`0–100`) và sắc thái (`auto`, `clear`, `dark`, `light`, `keep`) đồng bộ cho cả 6 widget.
- `--all-screens`: áp dụng Top Panel + Floating Dock trên mọi màn hình đang kết nối.
- `--dock-backdrop blur|popout`: chọn nền Dock KWin Blur hoặc popout.
- `--skip-continuity` / `--with-continuity`: bỏ qua hoặc bật cài dịch vụ Phone Continuity `macos-continuity.service` (mặc định tự bật khi có sẵn `dbus_next` & `aiohttp`).
- `--with-packages` / `--with-boot-themes`: tuỳ chọn opt-in (cần `sudo`) cài thêm RPM Fedora còn thiếu hoặc theme SDDM/Plymouth.
- `--restore --restart` / `--uninstall`: khôi phục bản backup (theme + panel) trước đó hoặc gỡ toàn bộ bộ widget.

| Phím tắt / Thao tác | Tính năng mở ra |
|---|---|
| `Meta` (Windows) / `Alt+F1` | Mở **App Grid Launcher Center** (Dock) |
| `Shift+Meta+Space` | Mở **Visual Intelligence** (OCR cục bộ / QR / Ask AI) |
| Click đồng hồ góc trên phải | Trượt mở **Notification & Widgets Center** |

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

- `--width 1440 --height 900`: chỉnh kích thước cửa sổ sandbox.
- `--with-app`: tự mở thêm Konsole bên trong sandbox để test Active App Name & App Menu.
- `--bwrap`: bọc thêm Linux mount namespace qua `bwrap` để ẩn `$HOME` thật.
- `--light`: chạy sandbox ở chế độ Light (mặc định: Dark).
- `--reset`: xoá trạng thái `.sandbox/tier2/` để boot lại layout sạch.

## Tuỳ chỉnh độ trong suốt Liquid Glass (kiểu CSS `opacity`)

Trong **Configure macOS Liquid Glass Top Bar → General → Liquid Glass** (hoặc chỉnh đồng bộ qua Control Center / `sync-glass.sh`):

- **Apply Liquid Glass transparency to parent Top Panel**: thay lớp nền đục của Top Panel bằng lớp kính trong suốt (giữ nguyên KWin Blur).
- **Glass tint mode**: `Auto (Follow Theme)`, `Clear Neutral`, `Dark Smoked`, `Light Frosted`.
- **Top Panel opacity (%)** (`0–70%`) và **Dropdown menu opacity (%)** (`10–80%`).
- **Specular intensity**: `Subtle` / `Balanced` / `Vivid` điều chỉnh độ sáng viền kính và hiệu ứng sheen.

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
│   ├── install-suite.sh            # Cài đặt trọn bộ: Theme macOS trước + 6 widget + bố cục + phím tắt + Glass + Phone Continuity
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
└── docs/
    ├── media/                      # Ảnh preview Dark/Light & Animated WebP minh hoạ tính năng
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

- Hoan nghênh mọi đóng góp — xem hướng dẫn tại [CONTRIBUTING.md](CONTRIBUTING.md) và lịch sử thay đổi tại [CHANGELOG.md](CHANGELOG.md).
- Dự án được phát hành theo giấy phép **MIT** — xem chi tiết trong [LICENSE](LICENSE).
