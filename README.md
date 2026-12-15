# macOS Liquid Glass Plasma Suite

Bộ widget (Plasmoid) phong cách **Liquid Glass-inspired** cho **KDE Plasma 6 (Wayland)**, chạy hoàn toàn ở **user-space** (thuần QML/JS, không sửa hệ điều hành, không cài gói dev).

## Demo tính năng

### Tổng quan toàn Suite (Dark Mode · Light Mode · Widgets A → F · App Grid)

![Tổng quan macOS Liquid Glass Plasma Suite](docs/media/demo-overview.webp)

### Chuyển đổi Dark Mode ↔ Light Mode trực tiếp (giữ nguyên Dock & bộ icon macOS)

Bộ Suite tích hợp [`scripts/switch-theme.sh`](scripts/switch-theme.sh) và nút **Appearance** ngay trong **Control Center**, đồng bộ tức thì Color Scheme (`MacSequoiaDark` ↔ `MacSequoiaLight`), Plasma Style (`MacSequoia-Dark` ↔ `MacSequoia-Light`), Aurorae Window Decoration, bộ icon/cursor `MacTahoe`, GTK 3/4, hình nền `Plasma-Tahoe` và sắc thái Liquid Glass trên cả 6 widget **mà không đụng tới bố cục Dock/TopBar hay khởi động lại `plasmashell`**.

| macOS Sequoia / Tahoe Dark Mode | macOS Sequoia / Tahoe Light Mode |
|---|---|
| ![macOS Dark Mode Preview](docs/media/preview-dark.png) | ![macOS Light Mode Preview](docs/media/preview-light.png) |

![Chuyển đổi trực tiếp Dark & Light Mode](docs/media/demo-theme-switch.webp)

### 1. Liquid Glass Top Bar & Global Menu (`com.macosglass.topbar`)

Tích hợp Logo Menu, tên ứng dụng đang focus và Global Menu (`File / Edit / View / Window / Help`) với nền kính KWin Blur.

![Top Bar & Global Menu](docs/media/demo-topbar.webp)

### 2. Tahoe Control Center, System Services & Appearance (`com.macosglass.controlcenter`)

Bố cục bong bóng nổi macOS 26 Tahoe với `System Services` (hiển thị tiến trình đang dùng camera/mic/quay màn hình), thanh trượt Display/Audio, thanh đồng bộ độ mờ Liquid Glass toàn Suite và tile **Appearance** chuyển Dark / Light Mode 1 chạm.

![Tahoe Control Center & System Services](docs/media/demo-controlcenter.webp)

### 3. Floating Dock, App Grid Launcher (`Meta`) & PipeWire Window Switcher (`com.macosglass.dock`)

Phóng to parabolic mượt theo con trỏ, hover bounce, tooltip Liquid Glass nổi, preview cửa sổ trực tiếp qua PipeWire, mở/focus Dolphin đúng tab Downloads/Trash và hỗ trợ ghim từ AppGrid (`dock-pin-bridge`) hoặc kéo-thả. Kèm **Liquid Glass App Grid Launcher Center** tích hợp sẵn (nhấn phím `Meta` hoặc click icon Launchpad).

![Floating Dock & PipeWire Window Switcher](docs/media/demo-dock.webp)

![Liquid Glass App Grid Launcher Center](docs/media/demo-appgrid.webp)

### 4. Dynamic Island (`com.macosglass.island`)

Biến khu vực giữa Top Bar thành **Dynamic Island** kiểu macOS 27 với hiệu ứng nở nguyên khối (`LayerShell` Monolithic Morph): Now Playing kèm equalizer & thanh âm lượng trực tiếp, Live Activities v2 (tiến trình copy/tải, thiết bị Bluetooth & pin/sạc), Privacy Live Badge, Pomodoro Timer và File Drop Shelf kéo thả.

![macOS 27 Dynamic Island Monolithic Morph](docs/media/demo-island.webp)

### 5. Notification & Widgets Center (`com.macosglass.notifications`)

Pill ngày/giờ góc phải Top Bar kèm badge thông báo chưa đọc; bấm vào (hoặc dùng phím tắt) để trượt mở **Notification & Widgets Center** Liquid Glass từ cạnh phải với thông báo gom nhóm, nút **Focus (DND)**, **Lịch tháng tương tác**, **Thời tiết**, **Pin & Thiết bị Bluetooth/KDE Connect**, và **World Clock**.

![Notification & Widgets Center Drawer](docs/media/demo-notifications.webp)

### 6. Visual Intelligence (`com.macosglass.visualintelligence` — `Shift+Meta+Space`)

Lớp phủ Liquid Glass đóng băng màn hình toàn cảnh khi nhấn `Shift+Meta+Space` hoặc click biểu tượng Lens trên Top Bar: khoanh vùng màn hình để chạy **OCR cục bộ** (`libtesseract`), **quét mã QR/Wi-Fi/URL**, tách nhanh **Email / SĐT / Link / Mã màu `#RRGGBB`** và tuỳ chọn **Ask AI**.

![Visual Intelligence Screen OCR & QR Overlay](docs/media/demo-visualintelligence.webp)

## Cấu trúc Monorepo

```text
macos-plasma-suite/
├── LICENSE                         # Giấy phép MIT
├── CHANGELOG.md                    # Nhật ký phiên bản theo chuẩn Keep a Changelog
├── shared/                         # Design tokens & Liquid Glass QML components dùng chung
├── plasmoids/
│   ├── topbar/                     # [A] com.macosglass.topbar — Logo Menu + Active App + Global Menu (v0.3.0)
│   ├── controlcenter/              # [B] com.macosglass.controlcenter — Tahoe Control Center + Suite Glass Sync (v0.1.0)
│   ├── dock/                       # [C] com.macosglass.dock — Floating Dock + App Grid Launcher (v0.1.0)
│   ├── island/                     # [D] com.macosglass.island — macOS 27 Dynamic Island Live Activity Pill (v0.1.0)
│   ├── notifications/              # [E] com.macosglass.notifications — Clock Pill + Right-Edge Drawer & Widgets (v1.0.0)
│   ├── visualintelligence/         # [F] com.macosglass.visualintelligence — Screen OCR / QR / Ask AI Overlay (v1.0.0)
│   └── dock-pin-bridge/            # Bridge ẩn cho phép "Pin to Task Manager" từ AppGrid/Kickoff ghim vào Dock
├── scripts/
│   ├── sync-shared.sh              # Đồng bộ shared/ vào từng widget
│   ├── preview.sh                  # Sandbox Cấp 1 (plasmawindowed cô lập)
│   ├── sandbox-desktop.sh          # Sandbox Cấp 2 (nested kwin_wayland + plasmashell)
│   ├── apply-topbar-layout.sh      # Đồng bộ bố cục Top Panel Left / Middle / Right
│   ├── apply-dock-layout.sh        # Cấu hình Bottom Floating Dock và chuyển launchers
│   ├── sync-glass.sh               # Đồng bộ độ mờ/kính Liquid Glass cho cả 6 widget cùng lúc
│   ├── visual-intelligence.sh      # Launcher & CLI cho Visual Intelligence (Shift+Meta+Space)
│   ├── setup-macos-theme.sh        # Cài bộ theme/Colors/Style/Icons/Cursors/Fonts/Wallpaper macOS (user-space)
│   ├── switch-theme.sh             # Chuyển nhanh Dark ↔ Light Mode trực tiếp (không reset Dock/TopBar)
│   ├── fix-dolphin-background.sh   # Giữ nền đục cho cửa sổ Dolphin khi dùng theme Darkly/Kvantum
│   ├── install-suite.sh            # Cài đặt toàn bộ Suite: Theme macOS trước + 6 widget + bố cục + phím tắt + Glass
│   ├── install.sh                  # Cài widget vào ~/.local/share/plasma/plasmoids
│   └── uninstall.sh                # Gỡ widget khỏi ~/.local/share/plasma/plasmoids
└── docs/
    ├── media/                      # Screencast Animated WebP minh hoạ tính năng
    └── specs/                      # Tài liệu thiết kế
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

- `--width 1440 --height 900`: chỉnh kích thước cửa sổ sandbox
- `--with-app`: tự mở thêm Konsole bên trong sandbox để test Active App Name & App Menu
- `--bwrap`: bọc thêm Linux mount namespace qua `bwrap` để ẩn `$HOME` thật
- `--light`: chạy sandbox ở chế độ Breeze Light (mặc định: Breeze Dark để nổi rõ Liquid Glass)
- `--reset`: xoá trạng thái `.sandbox/tier2` để boot lại layout sạch

## Tuỳ chỉnh độ trong suốt Liquid Glass (kiểu CSS `opacity`)

Trong **Configure macOS Liquid Glass Top Bar → General → Liquid Glass**:

- **Apply Liquid Glass transparency to parent Top Panel**: thay lớp nền đục của Top Panel bằng lớp kính trong suốt (giữ nguyên KWin Blur).
- **Glass tint mode**: `Auto (Follow Theme)`, `Clear Neutral`, `Dark Smoked`, `Light Frosted`.
- **Top Panel opacity (%)** (`0–70%`, mặc định `18%`) và **Dropdown menu opacity (%)** (`10–80%`, mặc định `34%`).
- **Specular intensity**: `Subtle` / `Balanced` / `Vivid` điều chỉnh độ sáng viền kính và hiệu ứng sheen.

## Cài đặt nhanh toàn bộ Suite (1 lệnh — khuyến nghị)

Script [`scripts/install-suite.sh`](scripts/install-suite.sh) tự động backup cấu hình hiện tại (cả theme lẫn panel), **chạy [`scripts/setup-macos-theme.sh`](scripts/setup-macos-theme.sh) trước ở user-space** để thiết lập bộ **Colors (`MacSequoia`), Application Style (`Darkly`/`Kvantum`), Plasma Style, Window Decorations, Icons (`MacTahoe`), Pointers (`MacTahoe`/`WhiteSur`), Fonts (`SF Pro Display`) & Wallpaper (`Plasma-Tahoe`)**, sau đó cài cả 6 widget + `dock-pin-bridge`, tạo/sắp xếp Top Panel 3 vùng chuẩn macOS 27, chuyển Bottom Panel sang Floating Dock (gỡ các widget KDE trùng trên thanh dưới), đồng bộ độ mờ Liquid Glass và gán sẵn phím tắt toàn hệ thống:

```bash
# 1. Xem trước kế hoạch cài đặt (không sửa file nào)
./scripts/install-suite.sh --dry-run

# 2. Cài đặt Theme macOS + toàn bộ Suite 6 widget và reload plasmashell
./scripts/install-suite.sh --restart

# Hoặc chỉ cài bộ theme/Colors/Style/Icons/Cursors macOS độc lập:
./scripts/setup-macos-theme.sh --mode dark --style auto

# Chuyển nhanh Dark <-> Light Mode trực tiếp (không reset Dock/TopBar):
./scripts/switch-theme.sh toggle
```

Các tuỳ chọn thường dùng của `install-suite.sh`:

- `--skip-theme`: bỏ qua bước thiết lập theme macOS, chỉ cài widget & bố cục panel.
- `--theme-mode dark|light`, `--theme-style auto|darkly|kvantum|breeze` và `--cursor auto|mactahoe|whitesur`: chọn giao diện sáng/tối, Application Style và con trỏ chuột.
- `--topbar-height 34 --topbar-bg` / `--transparent-topbar`: chỉnh chiều cao và kiểu nền Top Bar (mặc định trong suốt không viền chuẩn Tahoe).
- `--glass-level 35 --tint auto`: chọn mức độ mờ kính (`0–100`) và sắc thái (`auto`, `clear`, `dark`, `light`, `keep`) đồng bộ cho cả 6 widget.
- `--all-screens`: áp dụng Top Panel + Floating Dock trên mọi màn hình đang kết nối.
- `--dock-backdrop blur|popout`: chọn nền Dock KWin Blur hoặc popout.
- `--with-packages` / `--with-boot-themes`: tuỳ chọn opt-in (cần `sudo`) cài thêm RPM Fedora còn thiếu hoặc theme SDDM/Plymouth.
- `--restore --restart` / `--uninstall`: khôi phục bản backup (theme + panel) trước đó hoặc gỡ toàn bộ bộ widget.

| Phím tắt / Thao tác | Tính năng mở ra |
|---|---|
| `Meta` (Windows) / `Alt+F1` | **App Grid Launcher Center** (Dock) |
| `Shift+Meta+Space` | **Visual Intelligence** (OCR cục bộ / QR / Ask AI) |
| Click đồng hồ góc trên phải | **Notification & Widgets Center** trượt cạnh phải |
| Tile **Appearance** trong Control Center (hoặc `./scripts/switch-theme.sh toggle`) | Chuyển **Dark ↔ Light Mode** trực tiếp |

## Cài đặt thủ công từng thành phần (Tuỳ biến chi tiết)

```bash
./scripts/install.sh topbar
# Gỡ bỏ khi cần:
./scripts/uninstall.sh topbar
```

### Bố trí Top Panel gợi ý trên KDE Plasma 6

1. Tạo/chỉnh một **Top Panel** (chiều cao ~`30–32px`, Panel Opacity: **Translucent**).
2. Sắp xếp widget từ trái sang phải:
   - **macOS Liquid Glass Top Bar** (`com.macosglass.topbar` — đã tích hợp sẵn Logo + Tên App + Global Menu `File / Edit / View / Window / Help` cho cả app KDE/Qt lẫn app không xuất DBusMenu)
   - **Panel Spacer** (`org.kde.plasma.panelspacer` — bật `Set Flexible Size`)
   - **System Tray** (`org.kde.plasma.systemtray`)
   - **Digital Clock** (`org.kde.plasma.digitalclock`)

Hoặc chạy script đồng bộ bố cục tự động (tự động backup trước khi sửa, giữ nguyên mọi cấu hình widget hiện có):

```bash
# Xem trước thay đổi (không sửa gì)
./scripts/apply-topbar-layout.sh --dry-run

# Chia 3 vùng Left / Middle (Weather) / Right
./scripts/apply-topbar-layout.sh --mode 3zone --middle weather --restart

# Chia 3 vùng Left / Middle (Clock) / Right
./scripts/apply-topbar-layout.sh --mode 3zone --middle clock --restart

# Chia 2 vùng chuẩn macOS (Left / Right) và gỡ widget org.kde.plasma.appmenu trùng (nếu có)
./scripts/apply-topbar-layout.sh --mode 2zone --replace-appmenu --restart

# Khôi phục lại cấu hình trước đó nếu cần
./scripts/apply-topbar-layout.sh --restore --restart
```

### Bố trí toàn bộ Suite (Widgets A → F) & Floating Dock gợi ý

```bash
# Cài toàn bộ bộ 6 widget (topbar, controlcenter, dock, island, notifications, visualintelligence)
./scripts/install.sh all

# Bố trí đầy đủ Top Panel 3 vùng: Left (TopBar) / Middle (Island) / Right (Visual Intelligence + Tray + Control Center + Notification Clock)
./scripts/apply-topbar-layout.sh --mode 3zone --ensure-topbar --ensure-island --ensure-visualintelligence --ensure-controlcenter --ensure-notifications --replace-clock --dry-run
# Áp dụng thật và khởi động lại plasmashell:
./scripts/apply-topbar-layout.sh --mode 3zone --ensure-topbar --ensure-island --ensure-visualintelligence --ensure-controlcenter --ensure-notifications --replace-clock --restart

# Đồng bộ độ mờ kính Liquid Glass cho cả 6 widget từ dòng lệnh (Clear ↔ Balanced ↔ Frosted)
./scripts/sync-glass.sh --level 45 --tint auto

# Kiểm tra kế hoạch chuyển Bottom Dock (giữ appgrid & import launchers đang ghim)
./scripts/apply-dock-layout.sh --dry-run
# Áp dụng:
./scripts/apply-dock-layout.sh --restart
```

## Giấy phép (License)

Dự án được phát hành theo giấy phép **MIT** — xem chi tiết trong [LICENSE](LICENSE).
