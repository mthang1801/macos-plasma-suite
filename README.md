<div align="center">

# macOS Liquid Glass Plasma Suite

**A macOS-inspired desktop for KDE Plasma 6 on Wayland** with Liquid Glass widgets, KWin blur and live switching between dark and light themes.

**English** · [Tiếng Việt](README.vi.md)

[![Release](https://img.shields.io/badge/release-v1.2.0-0A84FF?style=for-the-badge)](https://github.com/mthang1801/macos-plasma-suite/releases/tag/v1.2.0)
[![KDE Plasma](<https://img.shields.io/badge/KDE%20Plasma-6%20(Wayland)-1d99f3?style=for-the-badge&logo=kde>)](https://kde.org/plasma-desktop/)
[![Fedora KDE](https://img.shields.io/badge/Fedora%20KDE-42%20–%2045-51A2DA?style=for-the-badge&logo=fedora&logoColor=white)](#supported-versions-fedora-kde-4245)
[![License: MIT](https://img.shields.io/badge/license-MIT-30D158?style=for-the-badge)](LICENSE)
[![Widgets](https://img.shields.io/badge/widgets-6%20Plasmoids-BF5AF2?style=for-the-badge)](#monorepo-structure)
[![Installation](https://img.shields.io/badge/install-Quick%20start-FF9F0A?style=for-the-badge)](#quick-installation)

</div>

---

## About

**macOS Liquid Glass Plasma Suite** brings an integrated, cohesive Liquid Glass desktop experience to **KDE Plasma 6 Wayland**: Top Menu Bar with hybrid Global Menu, Tahoe Control Center with System Services & live Dark/Light switching, Floating Dock with parabolic zoom & `Meta` App Grid Launcher, macOS 27 Dynamic Island with Monolithic Morph & **Phone Continuity (iPhone BLE ANCS + Android KDE Connect)**, right-edge Notification & Widgets Center, and `Shift+Meta+Space` Visual Intelligence screen OCR & QR scanning.

Widgets and theme settings live in your user profile. The installer backs up the panel and theme configuration. The optional iPhone Bluetooth LE system service needs administrator access. See [Quick installation](#quick-installation) for the default features and the separate AI setup.

[![Watch the desktop tour in English, 1080p at 60 fps](docs/media/promo-60fps.jpg)](docs/media/macos-plasma-suite-promo-60fps.mp4)

**[Watch the desktop tour](docs/media/macos-plasma-suite-promo-60fps.mp4)** · 1080p60 · 2:00 · English

- **0:33 · Vietnamese Lunar Calendar** — Two-line solar & lunar calendar with first-of-month, leap month `N` markers and hover tooltips (offline 1900–2100).
- **0:59 · Live** — Copy an iPhone verification code, handle a call, reply on Android, share clipboard text and ring a phone.
- **1:31 · Island AI** — Ask about the weather, queue a follow-up and see what to pack for Da Lat.
- **1:45 · One-Command Setup** — Clone and install the full suite in a single command with `./scripts/setup-all.sh`.

<sub>Recorded in an isolated Plasma session with simulated phones and sample chats. Compatible with Fedora KDE 42–45 (Plasma 6.3–6.8), Arch and Debian/Ubuntu. The OCR view comes from the project demo. Original 1:30 promo on [YouTube](https://www.youtube.com/watch?v=0JLFfjljgrY) or [MP4](docs/media/macos-plasma-suite-promo.mp4). Music by Kevin MacLeod, [“Beauty Flow”](https://incompetech.com/) ([CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)), edited for length.</sub>

## Dark & Light Mode Previews

Supports seamless, **Dock-safe** live toggling between **Dark** and **Light** modes (`MacSequoia-Dark` / `MacSequoia-Light`, KWin Blur surfaces, Aurorae window decorations, GTK 3/4, Dolphin, and all 6 Liquid Glass widgets) directly from Control Center or the CLI without breaking your Floating Dock icons or panel layout.

| Dark Mode (Liquid Glass Dark)                                             | Light Mode (Liquid Glass Frosted Light)                                     |
| ------------------------------------------------------------------------- | --------------------------------------------------------------------------- |
| ![macOS Liquid Glass Plasma Suite Dark Mode](docs/media/preview-dark.png) | ![macOS Liquid Glass Plasma Suite Light Mode](docs/media/preview-light.png) |

![Switching from dark to light and back with Dolphin open and the Dock in place](docs/media/demo-theme-switch.webp)

## Feature Demos

### Full Suite Overview (Widgets A → F · App Grid)

![macOS Liquid Glass Plasma Suite Overview](docs/media/demo-overview.webp)

### Island AI · Chat with Gemini in the Island (preview, optional)

Island AI adds a sixth tab for chatting with Gemini through the Antigravity CLI. Follow [both installation steps](#quick-installation) to enable it. This Vietnamese-language preview is supported only on the project owner's desktop. Text chat and editing have been tried there with the real CLI. Files, voice and conversation deletion have only been tried in a VM.

**Ask a follow-up while Gemini is answering.** Once Gemini receives a prompt, **Đang suy luận…** appears until the first words arrive. Press Enter again to queue your next question. The input clears immediately. Choose **Hủy** to bring a queued message back to the input, or let it send automatically when the reply finishes.

![Queueing a follow-up, cancelling it, then sending it again as a weather table and source links arrive](docs/media/demo-island-ai-queue.webp)

The clips show the real interface running offline with scripted answers, sample sources and invented conversations. The weather and response times are illustrative.

<details>
<summary>Watch how to edit a sent prompt</summary>

Hover over a message and click the pencil. Edit the text and press Enter to ask again.

![Editing a packing question to specify a walking trip](docs/media/demo-island-ai-edit.webp)

</details>

<details>
<summary>Watch how to attach a file with @, change models and resume a chat</summary>

![A question, a streamed answer, an attached file, the model menu, the history list and going on with an earlier conversation](docs/media/demo-island-ai.webp)

To share a picture alongside a file, paste it into the composer. Review the attachments before approving the first upload.

![Choosing an @ folder, attaching a text file, pasting a picture, approving the upload and stopping the reply](docs/media/demo-island-ai-composer.webp)

</details>

* **[Chat](docs/island-ai/README.md).** Scroll wide tables horizontally, open links by source name, copy formatted answers and rate replies. [Resize the popup](#resize-the-island) from any tab.
* **[Composer](docs/island-ai/composer.md).** Pictures, PDF and text files by button, drag or paste, files found with `@`, a consent question, stop. Correct a message you already sent.
* **[History](docs/island-ai/history.md).** Saved conversations with search, rename, pin, archive, delete and download. Go on with an earlier one.
* **[Models and voice](docs/island-ai/models-voice.md).** Choose the Gemini model and effort. Record a clip and send it.
* **[Privacy](docs/island-ai/privacy.md).** What goes to Google and when, what stays on disk (not encrypted), the sandbox.
* **[Chat limits](docs/island-ai/tools.md).** Island AI runs in isolation. You choose which files to attach. Gemini cannot edit files or run commands on your desktop.

Tried with real accounts in the VM: text, a picture, a note, a PDF, two synthetic voice clips, a model change, stop and going back to an earlier conversation. A real microphone has not been tried.

**Before a real chat:** Island asks the CLI to use no paid credits. It cannot check that this is followed, so turn AI credit overages off yourself first: in `agy`, `/config`, **Use AI Credits** off, and the same in the Antigravity app if you use it ([details](docs/island-ai/privacy.md#what-goes-to-google-and-when)).

The look follows the [approved drawing](docs/specs/assets/2026-12-23-island-ai-v2.html). The work follows the [plan](docs/superpowers/plans/2026-12-23-island-ai-ui-v2-history.md).

**Measured from 23 to 25 December 2026** ([method and limits](island-ai/README.md#p05n7)):

| What | Target | Measured |
| --- | --- | --- |
| First page of the history list, 1,000 conversations (p95) | ≤ 50 ms | 0.50 ms, search 0.69 ms |
| First page of a 1 MiB conversation (p95) | ≤ 50 ms | 1.9 and 4.2 ms |
| Writing a message to disk (p95) | ≤ 20 ms | 4.5 to 9.2 ms |
| Rebuilding the index, 50 MiB | ≤ 2 s | 0.36 s at most, file cache warm |
| Zip of 50 MiB | ≤ 5 s, ≤ 8 MiB extra memory | 0.24 to 1.84 s, 1.2 MiB |
| Memory growth of `plasmashell`, 40 cycles | ≤ 128 KiB per cycle | within the limit in 6 of 6 runs |

The first five rows time the history store alone, without D-Bus or drawing. In the memory runs, all 6 also raised a warning about the level: `plasmashell` ended 23 to 32 MiB higher, above the 20 MiB at which the test warns. Most of that comes with the first use. Those cycles open the tab and the history; they send no message.

<details>
<summary><b>Try it in the VM</b> (for contributors)</summary>

You need KVM, a clean Fedora 43 disk made by `island-ai/tests/baseline/render/prepare43.sh` and the matching live ISO. Changes to the VM are discarded when it closes.

```bash
cd island-ai
# Scripted answers: no account and no network
tests/agyvm/kde/interactive/run.sh "$iso" "$disk" demo
# Automatic check without signing in (the VM needs internet access)
tests/agyvm/kde/interactive/run.sh "$iso" "$disk" check
# Real chat: sign in inside the VM with a dedicated test account
tests/agyvm/kde/interactive/run.sh "$iso" "$disk" manual 0
```

A manual session allows five messages. Use synthetic text only. Read the [full instructions](island-ai/README.md#p05m) before starting.

</details>

<details>
<summary><b>Design and measurements</b></summary>

- **Plan** · [Go + QML design and release criteria](docs/specs/2026-12-16-island-ai.html), in Vietnamese.
- **Desktop** · [Frame scheduling and text latency](island-ai/README.md#p05g), [Chat and Vietnamese input](island-ai/README.md#p05f), [Wayland window ownership](island-ai/README.md#p05e), [Qt Quick measurements](island-ai/README.md#p02d), [opening benchmarks](island-ai/README.md#p02c) and [low-memory checks](island-ai/README.md#p02b).
- **Agent** · [New look and history](island-ai/README.md#p05n7), [Composer context, models and voice](island-ai/README.md#p05n6), [Resizable tab and leak checks](island-ai/README.md#p05n5), [Agent panel memory](island-ai/README.md#p05n4), [Agent panel sandbox](island-ai/README.md#p05n2), [Mockup and plan](docs/specs/2026-12-16-island-ai.html#agent-panel), [Interactive VM trial](island-ai/README.md#p05m), [Desktop stability](island-ai/README.md#p05l), [Fault recovery](island-ai/README.md#p05k), [Ask Review / Auto plan](docs/specs/2026-12-16-island-ai.html#modes), [MCP discovery and CLI settings](island-ai/README.md#p05j), [CLI memory, CPU and low-RAM checks](island-ai/README.md#p05i), [Authentication and KDE Live sandbox](island-ai/README.md#p05h1), [Offline CPU and memory measurements](island-ai/README.md#p05d), [READ and SHARE checks](island-ai/README.md#p05c), [network isolation](island-ai/README.md#p05b) and [offline ACP handshake](island-ai/README.md#p05a).

</details>

### 1. Liquid Glass Top Bar & Hybrid Global Menu (`com.macosglass.topbar`)

Combines the System Logo Menu, per-monitor active app indicator, and a unified Global Menu (`File / Edit / View / Window / Help`) supporting both native DBusMenu (`org.kde.kappmenuview` HTTP bridge with cascading submenus and Help search) and non-DBusMenu apps over a borderless KWin Blur glass surface.

![Opening the system menu, then moving across File, Go, Window and Help](docs/media/demo-topbar.webp)

### 2. Tahoe Control Center, System Services & Dark/Light Switch (`com.macosglass.controlcenter`)

macOS 26 Tahoe floating-bubble Control Center featuring live **System Services** (camera / microphone / screen-capture process detection), multi-display Brightness & PipeWire Audio sliders, a **Suite-Wide Liquid Glass** intensity/tint slider, click-to-focus **Now Playing** card, Focus (DND), and a **Dark / Light** appearance toggle right beside Bluetooth.

![Dragging the Liquid Glass slider in Control Center and watching the tint change](docs/media/demo-controlcenter.webp)

### 3. Floating Dock, App Grid Launcher (`Meta`) & PipeWire Window Switcher (`com.macosglass.dock`)

Move the pointer across the Dock. Each icon lifts and bounces as the pointer reaches it, nearby icons grow with it, and a Liquid Glass tooltip shows the app name. This Plasma sandbox recording uses 56 px icons, **Parabolic hover zoom** at **165%** and **Hover bounce**.

![Floating Dock icons magnify, bounce and settle as the pointer moves across them](docs/media/demo-dock-hover.webp)

The Dock also supports live PipeWire window previews, cycling between windows and opening `Downloads` or `Trash` in Dolphin. Drag to reorder pinned apps. The `dock-pin-bridge` keeps the order in sync.

![Opening and minimizing Dolphin from the Dock](docs/media/demo-dock.webp)

Press `Meta` or click Launchpad to open the **App Grid**.

![Opening App Grid from the Dock and browsing apps by category](docs/media/demo-appgrid.webp)

### 4. Dynamic Island & Phone Continuity (`com.macosglass.island` + `continuity/`)

Click the capsule at the top of the screen to expand **Dynamic Island** in place on Wayland. These clips show the widgets running in an isolated Plasma session with sample files, silent tracks in VLC and simulated phone events.

#### Resize the Island

Drag a bottom corner to change both dimensions, or drag a side to change the width. The tabs share your preferred size and remember it after you close and reopen the Island. The popup fits the available screen space and each tab's minimum size, up to 600 × 800 in the default layout.

![Expanding and shrinking AI, switching to Timer, closing the Island and reopening Play and AI at the saved size](docs/media/demo-island-resize.webp)

#### Play · Now Playing

Pause, seek, resume, drag the volume slider and skip to the next track. Click the player name, artwork or title to focus its window (`Raise()` or `TaskManager`). A link to the original page appears when the player provides `xesam:url`.

![The music capsule expands into playback controls, then returns to the visualizer with a new track](docs/media/demo-island.webp)

#### Live · iPhone

Click a Messenger banner to read the full message in **Live**. Collapse the card, copy a one-time code and decline an incoming call.

**Call controls** send an action to the iPhone over Bluetooth LE [ANCS](https://developer.apple.com/library/archive/documentation/CoreBluetooth/Reference/AppleNotificationCenterServiceSpecification/Specification/Specification.html). The buttons depend on what iOS offers for that notification. **Accept** answers on the phone. Dynamic Island doesn’t route audio or video to the computer’s speakers, microphone or webcam.

![Opening and collapsing a Messenger notification, copying an OTP and declining an iPhone call](docs/media/demo-island-iphone.webp)

#### Live · Android and background activity

Reply to Telegram inline through **KDE Connect**. Pause and resume a transfer, then collapse the Island to follow its progress and see the headphones’ battery level. **Live Activities** also shows power and charging alerts.

![Opening a Telegram notification from a Pixel 9 and typing a reply inside Live](docs/media/demo-island-android.webp)

#### Privacy and Timer

Check which apps are using the camera and microphone, then start a Pomodoro. When both activities are running, click the small timer beside the privacy badge to pause, add a minute or resume.

![Checking Privacy, starting a 25-minute timer, pausing, adding a minute and resuming](docs/media/demo-island-focus.webp)

#### Shelf · Drag and drop

Drag files from Dolphin onto the capsule. Remove one, click the file count to reopen the list, then click **Clear**. The original files stay in their folder.

![Three files dragged into the Shelf, one removed and the remaining two cleared](docs/media/demo-island-shelf.webp)

#### Island AI tab (preview)

See the [Island AI demos](#island-ai--chat-with-gemini-in-the-island-preview-optional) and follow [step 2 of the installation guide](#2-enable-or-update-island-ai-optional-preview) to add the sixth tab.

### 5. Notification & Widgets Center (`com.macosglass.notifications`)

Top-right clock/date pill showing Focus status and unread count badges; click (or trigger shortcut) to slide open the right-edge **Notification & Widgets Center** featuring grouped notifications, Focus (DND) toggle, interactive monthly calendar, weather summary, battery/KDE Connect/Bluetooth levels, and world clocks.

A message with a web address gets a button that opens it. With the optional agent, the Center also keeps a [notification history](#notification-history) on disk.

Click a group header to see more notifications. Click an individual notification to open the corresponding message, email, or item when the sender supports it. If no open action is available, the drawer can switch to a matching running window identified by KDE. Collapsed groups show the newest item. Click an iPhone card here or in **Dynamic Island → Live** to read the full synced text. Click again to collapse it. Clicking an iPhone notification banner on the Island opens that item in Live.

![Opening the drawer, browsing the calendar and clearing a transfer notification](docs/media/demo-notifications.webp)

### 6. Visual Intelligence (`com.macosglass.visualintelligence` — `Shift+Meta+Space`)

Freeze-frame Liquid Glass screen region overlay (`Shift+Meta+Space` or Top Bar lens icon) with **offline local OCR** (`libtesseract`), zero-dependency ISO **QR code scanner** (URL / Wi-Fi / Email / Phone / OTP), smart clickable **Email / Phone / Link / `#RRGGBB` Hex** entity extraction, and optional privacy-first **Ask AI**.

![Selecting a meeting invitation on screen and reading the extracted text in the OCR panel](docs/media/demo-visualintelligence.webp)

---

## Phone Continuity (iOS & Android Sync)

Connect **iPhone** and **Android** to Dynamic Island through the local `macos-continuity.service`. The iPhone Bluetooth LE helper runs as a system service. No cloud relay or third-party iOS app is required.

![A simulated Pixel and iPhone share the Live tab with messages, a clipboard update and an incoming call](docs/media/demo-continuity.webp)

<details>
<summary>View High-Resolution Static Overview (iPhone 16 Pro BLE ANCS + Android Pixel 9 KDE Connect)</summary>

![Phone Continuity Overview — iPhone BLE ANCS and Android KDE Connect](docs/media/preview-continuity.png)

</details>

### Capability Matrix: iPhone vs. Android

| Feature | iPhone (BLE ANCS + Shortcuts/Web) | Android (KDE Connect D-Bus) |
| --- | --- | --- |
| **3rd-Party Phone App Required?** | **No** (built-in iOS Bluetooth + Safari / Shortcuts) | **KDE Connect** (Play Store / F-Droid; or zero-app Chrome `/setup`) |
| **Messages & App Notifications** | Real-time background push via **Bluetooth LE ANCS** | Real-time push via **KDE Connect D-Bus** |
| **Smart 1-Tap OTP Extraction** | Auto-detects 4–8 digit OTP codes with green **1-click copy** pill | Auto-detects 4–8 digit OTP codes with green **1-click copy** pill |
| **Incoming call alerts** | Voice and video call banners with `Accept` or `Decline` when available | Call banner with `Mute` to silence the ringtone |
| **Inline Quick Reply & Remote Dismiss** | Remote **Dismiss** (`×`) synced back to iPhone | **Inline Quick Reply** (`Reply`) + Remote **Dismiss** (`×`) |
| **2-Way Universal Clipboard** | Instant `/setup` Web Clipboard or **Back Tap** (`×2` Send / `×3` Paste) via Apple Shortcuts | **100% Automatic** 2-way sync + instant push on **`Send`** |
| **Battery, Charging & Find Phone** | Live iPhone battery badge via BLE GATT | Live battery + **`⚡` charging badge** + **`Ring`** (Find My Phone) |
| **Auto-Reconnect** | Automatic over **Bluetooth alone** (notifications, calls & battery) | Automatic over **same Wi-Fi / LAN** |

### Step-by-Step Pairing Guide

#### Step 1 — Enable & Verify the Continuity Service on KDE Linux (1-Time Setup)

The suite enables `macos-continuity.service` when its dependencies and the systemd user session are available. Check the status before pairing. If the installer skipped this step, install the missing dependencies and run the standalone setup.

```bash
# Install & enable the user-space systemd daemon (prints pairing QR)
./scripts/setup-continuity.sh --install

# Show the QR code again anytime (or click "QR Pair" inside Dynamic Island -> Live tab)
./scripts/setup-continuity.sh --qr

# Check live connection status for both iPhone (ANCS) and Android (KDE Connect)
./scripts/setup-continuity.sh --status
```

#### Step 2 — Pair iPhone over Bluetooth for messages, OTPs and call alerts

1. Make sure `macos-continuity.service` is running (`./scripts/setup-continuity.sh --status` shows `BLE Adv: True`).
2. **Initiate pairing from the iPhone side** *(important: do **not** click "Add New Device" from KDE Bluetooth Settings, as that pairs Classic Audio `BR/EDR` only without BLE ANCS)*:
   - On your **iPhone**, open **Settings → Bluetooth** → look under **Other Devices** (*Thiết bị khác*) and tap your Linux host (`<hostname>`, e.g. `fedora`).
   - Accept the pairing prompt on both iPhone and KDE, then tap **Allow** when iOS asks to share notifications (or tap **`ⓘ`** next to the device → enable **Share System Notifications** / *Chia sẻ thông báo hệ thống*).
   - *(If your PC was previously paired via Classic Bluetooth only and does not show up under Other Devices, tap **`ⓘ` → Forget This Device** on iPhone and remove the old device in KDE Bluetooth / `bluetoothctl remove <MAC>`, then pair fresh from iPhone.)*
3. Dynamic Island can now show shared messages, OTPs, voice and FaceTime video call alerts, and the iPhone battery level. The bridge reconnects over BLE when your iPhone is nearby.

> **Why the setup asks for `sudo` once:** after a restart of the computer, BlueZ also lets a paired iPhone in over classic Bluetooth. The iPhone then prefers that, and there it announces notifications but never sends their text. The setup therefore installs a small system service, `macos-iphone-le.service`, which keeps paired iPhones on Bluetooth LE each time Bluetooth starts. Headsets and other devices are left alone.
> **The price:** an iPhone can not use this computer as a speaker or for calls. To give that back, run `./scripts/setup-iphone-le.sh --uninstall`, or install with `./scripts/setup-continuity.sh --install --no-iphone-le`.
> If messages stop, look at `./scripts/setup-iphone-le.sh --status`. If it is missing, run `./scripts/setup-iphone-le.sh --install` in a terminal.

#### Step 3 — Enable 2-Way Clipboard on iPhone (Zero 3rd-Party Apps)

> Because iOS does not expose a public Bluetooth Clipboard profile to non-Apple hosts, 2-way clipboard uses your local LAN / Tailscale HTTP bridge (`http://<hostname>.local:8765`).

1. Make sure your iPhone and KDE PC are on the **same Wi-Fi** (or **Tailscale**).
2. Scan the QR code from `./scripts/setup-continuity.sh --qr` (or click **`QR Pair`** inside Dynamic Island → **Live** tab) with your iPhone Camera to open the local **`/setup`** page.
3. Choose either workflow (or use both):

- **Option A — Instant Browser Clipboard (0 Shortcut setup):**
  - On the `/setup` page in Safari, paste or type any text/link into the input box and tap **Send to KDE** (`Ctrl+V` is immediately ready on Linux), or tap **Pull from KDE** → **Copy to iPhone**.
  - *Tip:* Tap Safari **Share → Add to Home Screen** to pin it as a 1-tap web clipboard app.

- **Option B — Ultra-Fast Back Tap (`Double Tap` = Send, `Triple Tap` = Paste) with Apple Shortcuts:**
  1. On the `/setup` page, tap **Copy Shortcut URL** (copies your ready-to-use mDNS link `http://<host>.local:8765/api/v1/clipboard?token=...` — **no HTTP Headers required**, and mDNS keeps working even if your LAN IP changes).
  2. **Create `Send to KDE` (1 action — avoids Shortcuts auto-linking Clipboard into the URL slot):**
     - Open Apple **Shortcuts** (*Phím tắt*) → tap **`+`** → name it **`Send to KDE`**.
     - Add **1 action**: **`Get Contents of URL`** (*Lấy nội dung của URL*) → tap `URL` and paste the **Shortcut URL** you copied.
     - Tap the expand arrow **`>`** → set **Method** (*Phương thức*) = **`POST`** → **Request Body** (*Yêu cầu nội dung*) = **`File`** (*Tệp*) → tap **`File`** and choose the built-in **`Clipboard`** (*Bảng ghi nhớ*) variable. Leave **Headers** empty.
     - *(Optional)* Add **`Vibrate Device`** (*Rung thiết bị*) at the end for subtle haptic confirmation without popping up JSON output.
  3. **Create `Paste from KDE` (2 actions):**
     - Tap **`+`** → name it **`Paste from KDE`**.
     - Add **`Get Contents of URL`** (*Lấy nội dung của URL*) → paste the same **Shortcut URL** (keep **Method: `GET`**).
     - Add **`Copy to Clipboard`** (*Sao chép vào bảng nhớ tạm*) → *(optional)* add **`Vibrate Device`**.
  4. **Assign to Back Tap:** Go to **Settings → Accessibility → Touch → Back Tap** (*Cài đặt → Trợ năng → Cảm ứng → Chạm mặt sau*) → scroll to the **Shortcuts** section at the bottom → assign **Double Tap** = `Send to KDE` and **Triple Tap** = `Paste from KDE`.

#### Step 4 — Pair Android (100% Automatic via KDE Connect)

1. Install **KDE Connect** from Google Play or F-Droid on your Android device and connect to the same Wi-Fi as your KDE PC.
2. Click **`Pair`** inside **Dynamic Island → Live tab** (or open `kdeconnect-app` / System Settings → KDE Connect) and accept the pairing request on both devices.
3. Ensure **Clipboard**, **Notification Sync**, **Telephony**, and **Find My Phone** plugins are enabled — Android notifications (with 1-tap **OTP** + inline **Reply** + remote **Dismiss**), incoming call **Mute**, battery/charging **`⚡%`**, **Ring**, and automatic 2-way clipboard sync immediately in Dynamic Island!
   *(Android devices without KDE Connect can also open the `/setup` page in Chrome to use the instant Web Clipboard.)*

#### Security & Privacy Architecture

- **100% Local Network Only:** The LAN API (`0.0.0.0:8765`) enforces an explicit IP allowlist accepting only loopback, RFC1918 private LAN (`192.168.0.0/16`, `10.0.0.0/8`, `172.16.0.0/12`), link-local, and Tailscale CGNAT (`100.64.0.0/10`).
- **256-Bit Secret Token:** Stored with `0600` permissions in `~/.config/macos-plasma-suite/continuity.json` and validated using constant-time `hmac.compare_digest` (supports `?token=`, `Authorization: Bearer ...`, and `X-Continuity-Token`).
- **Loopback-Only Widget Bridge:** Dynamic Island communicates exclusively over `127.0.0.1:18765` via lightweight long-polling — zero cloud servers, zero external relays, and zero background subprocess polling.

---

## Quick installation

Run these commands in your Plasma 6 Wayland session as your normal user and wait until the panels have loaded.

### One-command full setup (recommended)

To install **every feature in a single command** on **Fedora KDE 42–45** (as well as Arch and Debian/Ubuntu Plasma 6) — missing system & runtime packages (Theme, `qt6-qttools`, ABI-matched Darkly, Vietnamese/English OCR, Phone Continuity, Island AI deps), macOS Tahoe theme, all 6 Liquid Glass widgets (with **Vietnamese Lunar Calendar** enabled by default), `macosglass-agent`, Top Panel + Floating Dock + shortcuts, Phone Continuity, and **Island AI** (when Go & `agy` are installed) with a single Plasma restart at the end:

```bash
git clone https://github.com/mthang1801/macos-plasma-suite && ./macos-plasma-suite/scripts/setup-all.sh
```

Or from inside an existing checkout:

```bash
./scripts/setup-all.sh --dry-run   # preview all steps without changing anything
./scripts/setup-all.sh             # full install + single Plasma restart
```

`setup-all.sh` forwards all flags to `scripts/install-suite.sh --full --restart`, creates an automatic backup before modifying settings, and supports overrides such as `--theme-mode light`, `--all-screens`, `--skip-island-ai`, `--skip-packages`, `--no-restart`, `--restore`, or `--uninstall`.

### Supported versions (Fedora KDE 42–45)

| Fedora KDE | Plasma / Qt6 stack | Darkly & Qt6 style handling | D-Bus & Window Decorations |
| --- | --- | --- | --- |
| **Fedora 42** | Plasma 6.3–6.5 · Qt 6.9 | Bundled `public/darkly-0.5.21.fc42.x86_64.rpm` (or COPR on `aarch64`) + Kvantum fallback | `qt6-qttools` (`qdbus-qt6`), auto-detects `aurorae` / `aurorae.v2` |
| **Fedora 43** | Plasma 6.5–6.7 · Qt 6.10 | ABI-matched `deltacopy/darkly` COPR (`fedora-43`) + Kvantum fallback | `qt6-qttools` (`qdbus-qt6`), `org.kde.kwin.aurorae.v2` |
| **Fedora 44** | Plasma 6.6–6.8 · Qt 6.11 | ABI-matched `deltacopy/darkly` COPR (`fedora-44`) + Kvantum fallback | `qt6-qttools` (`qdbus-qt6`), `org.kde.kwin.aurorae.v2` |
| **Fedora 45** | Plasma 6.8+ · Qt 6.12 | ABI-matched `deltacopy/darkly` COPR (`fedora-45`) + Kvantum fallback | `qt6-qttools` (`qdbus-qt6`), `org.kde.kwin.aurorae.v2` |

Other Plasma 6 Wayland distros (Arch Linux `pacman`, Debian/Ubuntu `apt-get`) are also supported by `setup-all.sh` using Kvantum/Darkly + `qdbus-qt6` / `qdbus6`.

### Step-by-step / user-space only installation

If you prefer to skip system package installation and start with the 5-tab Dynamic Island (adding Island AI separately later), use `install-suite.sh` directly:

The default setup checks for `unzip`, `kwriteconfig6`, `kpackagetool6`, `jq`, `python3` and `qdbus` or `qdbus-qt6`. Read the dry run's warnings before installing. Missing optional dependencies can leave a feature unavailable even after setup completes.

```bash
./scripts/install-suite.sh --dry-run
./scripts/install-suite.sh --verbose --restart
```

The [installer](scripts/install-suite.sh) backs up your panel and theme settings, installs the theme, six widgets (including Vietnamese Lunar Calendar) and Dock pin bridge, sets up the panels, glass and shortcuts, then restarts Plasma. **Dynamic Island starts with five tabs** unless `--with-island-ai` or `--full` is passed. All tabs support resizing and remember the size you choose.

| Component | What to check |
| --- | --- |
| Visual Intelligence, clipboard and alerts | Check for Spectacle, Python Pillow, Tesseract with the OCR languages you use, `wl-copy` and `notify-send`. The suite only warns if these tools are missing. |
| System Services and notification history | The installer tries to build the agent with Cargo. If that fails, the suite can still finish. Run `./scripts/setup-agent.sh --status`. |
| Phone Continuity | Requires Python modules `dbus_next` and `aiohttp` and a systemd user session. The iPhone Bluetooth LE service requests `sudo`. Use `--skip-continuity` to skip the bridge. Check with `./scripts/setup-continuity.sh --status`. |
| Island AI | Optional sixth tab with a separate helper. Follow step 2 for a new installation or an update. |

### 2. Enable or update Island AI (optional preview)

After a fresh install, wait for the panel to return and check the five tabs. Read the [requirements](docs/island-ai/README.md#what-you-need) first. You need Go 1.27+, the Antigravity CLI (`agy`) and its sign-in. Disable [paid credit overages](docs/island-ai/privacy.md#what-goes-to-google-and-when) before chatting. Finish any active reply and back up local Island edits. Setup replaces the whole widget and asks before restarting Plasma.

```bash
go -C island-ai mod download
./scripts/setup-island-ai.sh
./scripts/setup-island-ai.sh --status
```

Check that the installed version matches the checkout. Open **AI** to use message editing, the thinking indicator, queued prompts with **Hủy**, scrollable tables and clickable source names. The shared size also applies to AI.

**Upgrading an existing installation?** The suite tries to restore an enabled AI tab if the installed helper version matches. If the versions differ, you may see only five tabs. Repeat step 2 after pulling AI changes to rebuild the helper. For an AI-only update, skip step 1.

To remove just the AI tab and keep conversations, run `./scripts/setup-island-ai.sh --remove`. Uninstalling the entire suite also removes the AI helper and keeps your conversations.

### Other installation options

To install just the theme, run `./scripts/setup-macos-theme.sh --mode dark --style auto`.

Live Dark ↔ Light theme switching from CLI (preserves Dock pins, panels and a wallpaper of your own):

```bash
./scripts/switch-theme.sh toggle   # or: dark | light | status
```

Common `install-suite.sh` options:

- `--full` / `--all`: one-command complete install (same preset used by `scripts/setup-all.sh`: runtime packages, theme, 6 widgets + Lunar Calendar, agent, continuity, Island AI, and a single restart).
- `--with-island-ai` / `--skip-island-ai`: enable or skip the 6th Dynamic Island AI tab inside `install-suite.sh`.
- `--skip-theme`: skip theme provisioning and install only the widgets & panel layouts.
- `--theme-mode dark|light` and `--theme-style auto|darkly|kvantum|breeze`: select initial appearance and Qt/KDE widget style.
- `--topbar-height 34 --topbar-bg` / `--transparent-topbar`: adjust Top Bar height and backdrop (borderless transparent Tahoe bar by default).
- `--glass-level 35 --tint auto`: synchronize frost level (`0–100`) and tint (`auto`, `clear`, `dark`, `light`, `keep`) across all 6 widgets.
- `--all-screens`: configure Top Panels and Floating Docks across every connected monitor.
- `--dock-backdrop blur|popout`: choose between KWin Blur capsule and popout backdrop on the Dock.
- `--skip-continuity` / `--with-continuity`: skip or explicitly enable the `macos-continuity.service` Phone Continuity daemon (enabled by default when `dbus_next` & `aiohttp` are available). It includes `macos-iphone-le.service`, for which it asks for `sudo`.
- `--skip-agent`: do not build, install or update `macosglass-agent` (see below). Without it there are no System Services events and no notification history; one that is installed already keeps running and storing.
- `--with-packages` / `--with-boot-themes`: opt-in (`sudo`) helpers for missing Fedora RPMs or SDDM/Plymouth boot themes.
- `--restore --restart` / `--uninstall`: cleanly restore your previous config backup (theme + panels) or uninstall all suite Plasmoids.

| Shortcut / Trigger         | Action                                                   |
| -------------------------- | -------------------------------------------------------- |
| `Meta` (Super) / `Alt+F1`  | Open **App Grid Launcher Center** (Dock)                 |
| `Shift+Meta+Space`         | Launch **Visual Intelligence** (Local OCR / QR / Ask AI) |
| Click top-right Clock pill | Slide open **Notification & Widgets Center**             |

## System Services agent (optional)

`macosglass-agent` is a small user service with seven jobs:

- It tells the Control Center when camera, microphone, screen capture, sleep blockers, location or Night Light change, so the Control Center does not have to keep running its Python probe.
- It tells the Control Center when the volume, mute or output device changes, and carries out its sound actions.
- It counts the trash for the Dock when something in it changes, and its program lists and starts the Dock's apps and folders.
- It asks applications for their menus for the Top Bar, instead of one resident Python process for each screen.
- Its program gets the weather, KDE Connect devices and world clocks for the Notification Center, and switches the theme and the glass for the Control Center.
- Its program takes the picture, reads text and QR codes, copies and asks the AI for Visual Intelligence.
- It keeps the [notification history](#notification-history) that the Notification Center shows.

Without the agent, or when it is stopped or not answering, the widgets use their Python helpers and the Center shows Plasma's own list. Nothing it reads leaves the machine, with two exceptions that are the same without the agent: the weather widget asks wttr.in for the place you set, and Ask AI sends your question with the text or picture to the AI you chose, when you ask.

Building it needs Rust with `cargo`. `install-suite.sh` installs it when `cargo` is found.

```bash
./scripts/setup-agent.sh --install     # build and install
./scripts/setup-agent.sh --status      # what is installed, and the service state
systemctl --user stop macosglass-agent # stop it until the next login or restart
./scripts/setup-agent.sh --uninstall   # stop and remove it; stored notifications stay
```

## Notification history

With `macosglass-agent` running, the Notification Center keeps your notifications through logouts and restarts, for 7 days unless you change that, and loads long lists a page at a time while you scroll.

**In the Center**

- Messages are grouped by app, and one group is open at a time. At most 500 groups are shown, the newest ones and the open one.
- While you are scrolled down, new messages do not move the list. A **↑ N new** button counts them and leads back to the top.
- **Clear All**, or **×** on a group, removes those messages and offers **Undo** for up to 5 seconds. **×** on a single message removes it at once. Nothing is deleted on the iPhone.
- A notification that you dismiss or act on, or that its app withdraws, leaves the history, if the agent is running at that moment. One whose popup simply times out stays, and so does one whose link you opened.

**What is stored, and where**

- App name and icon name, title (up to 512 characters), text (up to 4,096) with the addresses of its links, time and urgency. Pictures are not stored.
- **It is not encrypted.** The texts, one-time codes included, are in `~/.local/share/macos-plasma-suite/history/` (under `$XDG_DATA_HOME` if you set it), readable by your account. Whoever can read your files, a backup or a disk snapshot can read them.
- Not stored: apps with "Show in history" switched off in Plasma's notification settings, and notifications their app marks as temporary. Switching an app off does not delete what is stored already, and if Plasma's settings cannot be read when the agent starts, no app is left out. Messages that were already waiting on the iPhone when it connected never reach the history.
- Messages older than the days kept are deleted, and at most 5,000 are kept. What you clear is hidden at once and deleted a few seconds after **Undo** has gone. Deleted entries are overwritten in the database, normally within half a minute; copies made by the file system (snapshots, backups, the SSD itself) are outside our control.
- A damaged database is set aside as `history.db.broken` and deleted after 7 days.

**Change the days, or switch it off**

In the widget's settings, under **General → Notification History → Days to keep** (0 to 30), then **Apply**.

- **0** switches the history off and deletes the stored messages. The Center shows Plasma's own list again.
- Switching it on again starts from an empty history. The Center then adds what Plasma still holds and is young enough, so those notifications come back. It does the same for what arrived while the agent was not running.
- While the agent is stopped or uninstalled, the stored messages stay on disk and nothing expires. `./scripts/setup-agent.sh --uninstall` names the folder for you to delete.

**Without the agent** the Center works as before, from Plasma's own list: at most 1,000 notifications, gone at logout. It also falls back to that list when the history cannot be written, for example on a full disk.

**Link buttons**

- A message with an `http://` or `https://` address gets an **Open link · example.com** button for each different address, at most three. The button names the real host, and nothing opens until you click it; your browser then gets the full address. An address with a user name in it (`https://bank.com@evil.example`) gets no button.
- iPhone messages from Messenger, Facebook, Zalo, WhatsApp, Telegram, Gmail, Instagram, X, Discord and Slack also get an **Open …** button under **Details**. It opens that app's web version, not the conversation.
- The iPhone sends only the beginning of a long message, so an address near its end may be missing or incomplete. Such a text ends in "…", and an address cut off there gets no button.

## Benchmarks & Install Size

Measured on 2026-12-22 with Plasma 6.7.6 on Fedora 43 (Ryzen AI 9 365, Radeon 880M, 27 GB RAM). Your numbers will differ with hardware, screens and other widgets.

### Install size

| Component                                          |        Size |      Files |
| -------------------------------------------------- | ----------: | ---------: |
| 6 widgets + `dock-pin-bridge`                      |      1.6 MB |        160 |
| Phone Continuity daemon                            |      0.2 MB |         10 |
| **Widgets only (`--skip-theme`)**                  | **~1.8 MB** |   **~170** |
| MacTahoe icons + pointers                          |       74 MB |     20,950 |
| Fonts                                              |       50 MB |         25 |
| GTK themes                                         |        9 MB |      3,460 |
| Tahoe wallpaper                                    |        9 MB |          5 |
| Kvantum, Plasma, Aurorae, KWin and color schemes   |        8 MB |       ~415 |
| **Full suite with theme**                          | **~152 MB** | **~25,000** |
| `macosglass-agent`, optional, not in the totals    |     13.5 MB |          1 |

- The icon theme is thousands of tiny files, so the full suite takes about **320 MB of real disk space** on Btrfs.
- A shallow clone (`git clone --depth 1`) downloads about 87 MB and takes 187 MB on disk.
- Packages added by `--with-packages` or `--with-boot-themes` are not included.

### Idle cost

`plasmashell` on two virtual screens, median of 3 cold starts. "Stock" has Kickoff, System Tray, Digital Clock and a Task Manager dock; "Suite" has all 6 widgets on both screens, with the Dock on one.

| Idle desktop                                 |  Stock |  Suite | Difference |
| -------------------------------------------- | -----: | -----: | ---------: |
| Memory (private + swap)                      | 308 MB | 357 MB |     +49 MB |
| `plasmashell` CPU, share of one core         |  0.2 % |  0.7 % |     +0.5 % |
| Background status checks, share of one core  |    0 % |  6.2 % |     +6.2 % |
| Longest UI freeze (10 ms sampling, 30 s)     |   none |   none |          — |

### Opening speed

Time from the open call until KWin shows the window, before its opening animation (21 opens each).

| Window                          | First open | Later opens (median) | Slowest later open |
| ------------------------------- | ---------: | -------------------: | -----------------: |
| Dynamic Island popup            |      38 ms |                 4 ms |               9 ms |
| Notification & Widgets Center   |      24 ms |                 4 ms |               6 ms |
| App Grid Launcher               |      18 ms |                 6 ms |               8 ms |
| Visual Intelligence overlay\*  |      55 ms |                16 ms |              17 ms |

\* Without the time KWin needs to take the screenshot.

### Long uptime on a real desktop

One daily-use desktop with two screens and other widgets installed, so these totals are higher than the idle table.

| `plasmashell`       | Before the uptime fix         | With the uptime fix (after v1.2.0)                    |
| ------------------- | ----------------------------- | ----------------------------------------------------- |
| UI freezes          | up to 1.4 s after 9.5 h       | none ≥ 20 ms in 30 s samples at 1, 2 and 4 h          |
| Memory              | grew by about 800 MB in 9.5 h | 306 MB at 1 min, 484 MB at 50 min, 507 MB at 4 h      |

Runs longer than 4 h with the fix have not been measured yet.

Reproduce the idle and opening numbers in an isolated session that never touches your desktop (about 8 minutes, needs `bwrap`):

```bash
SAMPLE=30 ./tests/bench/measure.sh
```

### Notification history

Measured on 2026-12-24 in an isolated session with two virtual screens, on the machine above. Each freeze and opening time is the **worst** of three rounds. The rounds of `main` ran in the night at a load average of 2 to 8, those with the history in the morning at 1 to 4, so read small differences as noise. The three rows on the idle desktop and the window come from `measure.sh` and read as in the tables above. The two agent rows are one run on a private bus, resident memory. The 100 / 5,000 row compares medians of 15 sessions each; single sessions lay between 302 and 317 MB. A dash: `main` has nothing to measure there. On a computer busy with other work, the freezes are longer.

| `plasmashell`                                                  | Before (`main`) | With the history | Limit  |
| -------------------------------------------------------------- | --------------: | ---------------: | -----: |
| Messages kept of 2,000 received in 60 s                        |           1,000 |            2,000 |    all |
| Longest UI freeze in that minute, Center closed                |          139 ms |            16 ms | 100 ms |
| Longest UI freeze in that minute, Center open                  |          217 ms |            32 ms | 100 ms |
| Longest UI freeze, "Clear All" with 1,000 messages             |          159 ms |            72 ms | 100 ms |
| First opening with 5,000 stored, until the list is drawn       |               — |            36 ms |  50 ms |
| Opening a group of 5,000 messages                              |               — |            28 ms | 100 ms |
| Longest UI freeze, scrolling those 5,000 down and back         |               — |            21 ms |  50 ms |
| Messages held in memory while scrolling                        |               — |              150 |    150 |
| Memory growth, scrolling through all 5,000 a second time       |               — |           0.5 MB |   1 MB |
| Memory of `plasmashell`, 100 / 5,000 messages scrolled through |               — |     310 / 309 MB |  +5 MB |
| Memory growth over the last 50 of 100 openings                 |               — |           0.2 MB |   1 MB |
| Memory of the idle desktop with the suite                      |          356 MB |           360 MB |      — |
| Center window shown, no messages: first opening                |           42 ms |            32 ms |      — |
| The same, later openings: median / slowest                     |       7 / 13 ms |         7 / 8 ms |      — |
| `macosglass-agent` after 50,000 notifications: at rest / peak  |               — |       12 / 18 MB |  30 MB |
| Stored history after 50,000 notifications                      |               — |           7.6 MB |  10 MB |

Repeat it, without touching your desktop (about 15 minutes, needs `cargo` and `bwrap`):

```bash
cargo build --release --locked --manifest-path agent/Cargo.toml
./tests/bench/test_history.sh
./tests/bench/measure.sh --agent   # the three idle and window rows
python3 tests/agent/soak.py agent/target/release/macosglass-agent --history   # the two agent rows
```

### Sound, trash and app list with the agent

Measured on 2026-12-24 on the machine above. "Python" is what the widgets do without the agent. The times are median / slowest of 20 runs of the helper or call alone, without the drawing. The volume was set on a private PipeWire, the app list (125 apps) and the trash were read on the real desktop.

| Step                                                     |     Python |     Agent | Limit |
| -------------------------------------------------------- | ---------: | --------: | ----: |
| Set the volume and read the new state                    | 48 / 87 ms | 25 / 27 ms |     — |
| Read the app list anew                                   | 65 / 75 ms | 14 / 19 ms |     — |
| Count the trash                                          | 52 / 85 ms |  1 / 2 ms |     — |
| Helpers started by the idle Dock in 40 s                 |          3 |         0 |     0 |
| Helpers and sound tools started by the idle, closed Control Center in 40 s | 0 | 0 | 0 |
| A change in the trash is shown after                     | up to 15 s | under 1 s |   1 s |
| Longest UI freeze while the agent works, is killed, hangs or restarts 10 times | — | 15 ms | 50 ms |
| Agent memory growth, 5,000 volume changes and 20,000 changes in the trash | — | 0 MB | 1 MB |

The idle CPU of `plasmashell` stays the same; what gets better is how soon a change shows and how long a click takes.

Repeat it in sandboxes with their own sound server, without touching your desktop (about 5 minutes, needs `cargo`, `bwrap` and PipeWire):

```bash
cargo build --release --locked --manifest-path agent/Cargo.toml
./tests/bench/test_r2.sh "$PWD/agent/target/release/macosglass-agent"
python3 tests/agent/audio_parity.py agent/target/release/macosglass-agent              # same state as Python
python3 tests/agent/audio_parity.py agent/target/release/macosglass-agent --time       # the volume row
python3 tests/agent/audio_parity.py agent/target/release/macosglass-agent --soak 5000  # the memory row
```

### Menus, widgets and theme with the agent

Measured on 2026-12-24 on the machine above. "Python" is what the widgets do without the agent. The times are median / slowest of 20 runs of the question or helper alone, without the drawing. The menus are those of a test application with 500 entries on a private bus; the other rows read the real desktop and changed nothing. The Top Bar row and the click come from an isolated session with two virtual screens and KWrite.

| Step                                                     |       Python |       Agent | Limit |
| -------------------------------------------------------- | -----------: | ----------: | ----: |
| Resident Python processes for two Top Bars               |            2 |           0 |     0 |
| Their private memory; growth of the agent instead        |        37 MB | under 0.1 MB |     — |
| Menu bar of an application                               | 1.7 / 2.8 ms | 0.4 / 1.0 ms |     — |
| Menu with 100 entries                                    | 7.9 / 9.2 ms | 1.0 / 1.7 ms |     — |
| Search in 500 entries                                    | 14 / 17 ms   | 1.1 / 1.7 ms |     — |
| Recent files                                             | 113 / 196 ms | 1.7 / 2.4 ms |     — |
| World clocks                                             | 47 / 59 ms   | 0.8 / 1.4 ms |     — |
| KDE Connect devices                                      | 54 / 109 ms  | 1.8 / 2.4 ms |     — |
| Theme: read the state                                    | 55 / 106 ms  | 1.1 / 2.3 ms |     — |
| Glass: work out the look of all widgets, without setting it | 45 / 60 ms | 4.5 / 5.3 ms |     — |
| Python helpers started by the three widgets in 60 s, idle | —           |           0 |     0 |
| One click on a menu entry arrives                        |         once |        once |  once |
| Agent memory growth, 20,000 menu questions and 1,000 menu bars that come and go | — | 0 MB | 1 MB |

The menu rows compare with the resident Python process. While that was not ready, each question started a Python of its own and took 110 to 160 ms.

Repeat it without changing your desktop (about 5 minutes, needs `cargo` and `bwrap`; `OLD_AGENT` is a `macosglass-agent` built from commit `d7742c8`):

```bash
cargo build --release --locked --manifest-path agent/Cargo.toml
./tests/bench/test_r3.sh "$PWD/agent/target/release/macosglass-agent" "$OLD_AGENT"   # Top Bar rows and the click
python3 tests/agent/menu_bench.py agent/target/release/macosglass-agent                # the menu rows
python3 tests/agent/menu_bench.py agent/target/release/macosglass-agent --soak 20000   # the memory row
python3 tests/agent/r3_parity.py agent/target/release/macosglass-agent                 # same answers as Python, read-only
python3 tests/agent/r3_parity.py agent/target/release/macosglass-agent --time          # the other rows
```

### Visual Intelligence with the agent

Measured on 2026-12-24 on the machine above, with pictures drawn for the test and the English text data. Time and peak memory are the median of 5 runs of the helper alone. The last row is from isolated sessions with two virtual screens (1920 × 1080): from the click until the text of the upper half is there, for the first / the second screen, one run each, with a stand-in for Spectacle. Other programs kept the machine busy (load average 4 to 8), so compare the two columns with each other; on the quiet machine an earlier build read the dark screen in 0.73 s, Python in 1.30 s.

| Step                                             |          Python |            Agent |
| ------------------------------------------------ | --------------: | ---------------: |
| List of the OCR languages, at every start        | 0.13 s / 34 MB  | under 0.01 s / 5 MB |
| Read a small picture                             | 0.66 s / 61 MB  | 0.30 s / 40 MB   |
| Read a whole dark screen                         | 2.07 s / 96 MB  | 1.29 s / 75 MB   |
| Read a whole screen with a QR code               | 1.60 s / 93 MB  | 1.53 s / 79 MB   |
| Copy a text                                      | 0.12 s / 34 MB  | under 0.01 s / 5 MB |
| Python helpers started for two starts of the widget and two readings | 8 | 0 |
| Click until the text is there                    | 1.19 / 1.26 s   | 0.62 / 0.40 s    |

Most of the time left is spent in Tesseract itself, which both use. 300 readings in one process added no memory after the first 50 (limit: 2 MB).

Repeat it without changing your desktop (about 2 minutes, needs `cargo`, `bwrap` and Pillow; `OLD_AGENT` is a `macosglass-agent` built from commit `1bf3959`):

```bash
cargo build --release --locked --manifest-path agent/Cargo.toml
python3 tests/agent/r4_parity.py agent/target/release/macosglass-agent                 # same answers as Python
python3 tests/agent/r4_parity.py agent/target/release/macosglass-agent --time          # time and memory
./tests/bench/test_r4.sh "$PWD/agent/target/release/macosglass-agent" "$OLD_AGENT"   # helpers started, click until text
cargo test --release --locked --manifest-path agent/Cargo.toml --test vision_leak      # the 300 readings
```

### iPhone link

Measured on 2026-12-25 on the machine above, with one iPhone and BlueZ 5.88.

| Step | Before | Now |
| --- | ---: | ---: |
| Requests for a message text that the iPhone answers after a restart | none, in 6 connections | all |
| Bluetooth service restarted, until notifications work again | never | 2 s |
| Old messages that come up as new when the iPhone connects again | 34 of 101 | 0 (the bridge remembers what it has shown) |
| Cost of the service at each start of Bluetooth | — | 0.05 s of CPU, 9 MB for under 1 s, then no process |

The tests need no Bluetooth and no root (under 30 s):

```bash
python3 -B -m unittest continuity.tests.test_iphone_le continuity.tests.test_shown_messages continuity.tests.test_continuity continuity.tests.test_ancs_recovery
./tests/continuity/test_iphone_le.sh
```

## Safe Sandbox Testing (Without Touching Your Live Desktop)

### Tier 1 — Single Widget Preview (`plasmawindowed`)

```bash
./scripts/preview.sh topbar
```

### Tier 2 — Full Nested KDE Plasma Desktop Window

Boot an isolated `kwin_wayland` + `plasmashell` session with its own D-Bus session and sandboxed `HOME`/`XDG_*` state under `.sandbox/tier2/`:

```bash
./scripts/sandbox-desktop.sh --with-app
```

Useful sandbox options:

- `--width 1440 --height 900`: set virtual display dimensions.
- `--with-app`: auto-launch Konsole inside the sandbox to test active app tracking & Global Menu.
- `--bwrap`: isolate real `$HOME` inside a Linux mount namespace via `bubblewrap`.
- `--light`: boot sandbox in Light mode (default: Dark mode).
- `--reset`: reset `.sandbox/tier2/` state for a clean layout boot.

## Liquid Glass Transparency Tuning

Under **Configure macOS Liquid Glass Top Bar → General → Liquid Glass** (or synced suite-wide via Control Center / `sync-glass.sh`):

- **Apply Liquid Glass transparency to parent Top Panel**: replaces opaque panel chrome with pure translucent glass while keeping KWin Blur intact.
- **Glass tint mode**: `Auto (Follow Theme)`, `Clear Neutral`, `Dark Smoked`, `Light Frosted`.
- **Top Panel opacity (%)** (`0–70%`) and **Dropdown menu opacity (%)** (`10–80%`).
- **Specular intensity**: `Subtle` / `Balanced` / `Vivid` rim highlights and pointer sheen.

## Monorepo Structure

```text
macos-plasma-suite/
├── README.md                       # English documentation (primary)
├── README.vi.md                    # Vietnamese documentation
├── CONTRIBUTING.md                 # Sandbox workflow, QML conventions, PR checklist
├── CHANGELOG.md                    # Keep a Changelog version history
├── LICENSE                         # MIT License
├── .github/                        # GitHub Issue Forms (YAML) & Pull Request template
├── shared/                         # Shared Design Tokens & Liquid Glass QML components
├── continuity/                     # User-space Phone Continuity daemon (iPhone BLE ANCS + Android KDE Connect + LAN /setup)
├── island-ai/                      # Island AI preview (Go helper + QML tab), optional, set up by its own script
├── public/
│   └── plasma6macos-plasma-theme.zip  # Bundled MacSequoia Color Schemes, Aurorae & Plasma styles
├── plasmoids/
│   ├── topbar/                     # [A] com.macosglass.topbar (v1.2.0)
│   ├── controlcenter/              # [B] com.macosglass.controlcenter (v1.2.0)
│   ├── dock/                       # [C] com.macosglass.dock (v1.2.0)
│   ├── island/                     # [D] com.macosglass.island (v1.2.0)
│   ├── notifications/              # [E] com.macosglass.notifications (v1.2.0)
│   ├── visualintelligence/         # [F] com.macosglass.visualintelligence (v1.2.0)
│   └── dock-pin-bridge/            # Hidden Task Manager pin bridge for AppGrid/Kickoff (v1.2.0)
├── scripts/
│   ├── setup-all.sh                # One-command full setup (packages, theme, 6 widgets + Lunar Calendar, agent, continuity, Island AI)
│   ├── install-suite.sh            # Theme, six widgets, panels, shortcuts and optional services
│   ├── setup-island-ai.sh          # Enable, update, check or remove the sixth Island tab
│   ├── setup-iphone-le.sh          # System service (sudo) that keeps paired iPhones on Bluetooth LE for their notifications
│   ├── setup-continuity.sh         # Install/manage macos-continuity.service (iPhone ANCS + Android KDE Connect) & print QR
│   ├── setup-macos-theme.sh        # User-space macOS Colors, Style, Icons, Cursors, Fonts & Wallpaper
│   ├── switch-theme.sh             # Dock-safe live Dark <-> Light theme switcher CLI
│   ├── install.sh                  # Install/upgrade plasmoids into ~/.local/share/plasma/plasmoids
│   ├── uninstall.sh                # Uninstall plasmoids from ~/.local/share/plasma/plasmoids
│   ├── apply-topbar-layout.sh      # Configure 2-zone / 3-zone Top Panel layouts
│   ├── apply-dock-layout.sh        # Configure Bottom Floating Dock, launchers & Meta shortcut
│   ├── sync-glass.sh               # Synchronize Liquid Glass opacity/tint across all 6 widgets
│   ├── sync-shared.sh              # Copy shared/ QML tokens & surfaces into each plasmoid
│   ├── visual-intelligence.sh      # Launcher & CLI for Visual Intelligence overlay
│   ├── fix-dolphin-background.sh   # Preserve solid Dolphin backdrop under Darkly/Kvantum
│   ├── preview.sh                  # Tier 1 isolated plasmawindowed preview
│   └── sandbox-desktop.sh          # Tier 2 nested kwin_wayland + plasmashell sandbox
├── tests/
│   ├── bench/                      # Isolated two-screen Plasma sessions: window placement tests & benchmarks
│   └── qml/                        # QML unit tests
└── docs/
    ├── media/                      # Light/Dark previews & Animated WebP feature demos
    ├── island-ai/                  # Island AI pages (preview, optional)
    └── specs/                      # Design specifications
```

## Manual Per-Widget Installation & Layout Scripts

```bash
# Install or update individual widgets (e.g. topbar, controlcenter, dock, island, all)
./scripts/install.sh topbar
./scripts/install.sh all

# Configure Top Panel (Left: TopBar / Middle: Island / Right: Visual Intelligence + Tray + Control Center + Notifications)
./scripts/apply-topbar-layout.sh --mode 3zone --ensure-topbar --ensure-island --ensure-visualintelligence --ensure-controlcenter --ensure-notifications --replace-clock --dry-run
./scripts/apply-topbar-layout.sh --mode 3zone --ensure-topbar --ensure-island --ensure-visualintelligence --ensure-controlcenter --ensure-notifications --replace-clock --restart

# Sync Liquid Glass level across all 6 widgets
./scripts/sync-glass.sh --level 45 --tint auto

# Configure Bottom Floating Dock & import pinned launchers
./scripts/apply-dock-layout.sh --dry-run
./scripts/apply-dock-layout.sh --restart

# Rollback or uninstall
./scripts/apply-topbar-layout.sh --restore --restart
./scripts/uninstall.sh all
```

## Contributing & License

- Contributions are welcome — please check [CONTRIBUTING.md](CONTRIBUTING.md) and [CHANGELOG.md](CHANGELOG.md).
- Released under the **MIT License** — see [LICENSE](LICENSE) for full details.

## Star History

<a href="https://www.star-history.com/#mthang1801/macos-plasma-suite&amp;Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=mthang1801/macos-plasma-suite&amp;type=Date&amp;theme=dark">
    <img src="https://api.star-history.com/svg?repos=mthang1801/macos-plasma-suite&amp;type=Date" alt="GitHub stars over time for mthang1801/macos-plasma-suite">
  </picture>
</a>
