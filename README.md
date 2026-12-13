# macOS Liquid Glass Plasma Suite

Bộ widget (Plasmoid) phong cách **Liquid Glass-inspired** cho **KDE Plasma 6 (Wayland)**, chạy hoàn toàn ở **user-space** (thuần QML/JS, không sửa hệ điều hành, không cài gói dev).

## Cấu trúc Monorepo

```text
macos-plasma-suite/
├── shared/                      # Design tokens & Liquid Glass QML components dùng chung
├── plasmoids/
│   ├── topbar/                  # [A] com.macosglass.topbar — Logo Menu + Active App Bar (Đã hoàn thiện)
│   ├── controlcenter/           # [B] Control Center popup (Giai đoạn 2)
│   └── dock/                    # [C] Floating Dock (Giai đoạn 3)
├── scripts/
│   ├── sync-shared.sh           # Đồng bộ shared/ vào từng widget
│   ├── preview.sh               # Sandbox Cấp 1 (plasmawindowed cô lập)
│   ├── sandbox-desktop.sh       # Sandbox Cấp 2 (nested kwin_wayland + plasmashell)
│   ├── install.sh               # Cài widget vào ~/.local/share/plasma/plasmoids
│   └── uninstall.sh             # Gỡ widget khỏi ~/.local/share/plasma/plasmoids
└── docs/specs/                  # Tài liệu thiết kế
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

## Cài đặt ra Desktop thật (khi đã test xong)

```bash
./scripts/install.sh topbar
# Gỡ bỏ khi cần:
./scripts/uninstall.sh topbar
```

### Bố trí Top Panel gợi ý trên KDE Plasma 6
1. Tạo/chỉnh một **Top Panel** (chiều cao ~`30–32px`, Panel Opacity: **Translucent**).
2. Sắp xếp widget từ trái sang phải:
   - **macOS Liquid Glass Top Bar** (`com.macosglass.topbar`)
   - **Application Menu** (`org.kde.plasma.appmenu` — Global Menu có sẵn của KDE)
   - **Panel Spacer** (`org.kde.plasma.panelspacer`)
   - **System Tray** (`org.kde.plasma.systemtray`)
   - **Digital Clock** (`org.kde.plasma.digitalclock`)

