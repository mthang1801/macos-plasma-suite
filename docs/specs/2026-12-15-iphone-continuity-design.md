# macOS Liquid Glass Plasma Suite — iPhone Continuity Bridge Design (`v1.0`)

## Goal
Provide a native-feeling **KDE Plasma 6 Wayland ↔ iPhone** Continuity experience integrated directly into **Dynamic Island (`com.macosglass.island`)**, running **100% in user-space** on Linux and requiring **zero third-party apps on iPhone**:
1. **Background iPhone Notifications & Calls** over native Bluetooth Low Energy **Apple Notification Center Service (ANCS)**.
2. **Bidirectional Universal Clipboard** between KDE Plasma (Klipper / Wayland `wl-copy` & `wl-paste`) and iOS via built-in **Apple Shortcuts** over LAN/Tailscale HTTP with QR onboarding.

---

## Architecture Overview

```text
+--------------------------+        BLE GATT (ANCS)         +------------------------------+
|          iPhone          | <============================> |   BlueZ D-Bus (hci0)         |
|  - Share System Notifs   |                                |                              |
|  - Apple Shortcuts       |      LAN / Tailscale HTTP      |   macos-continuity.service   |
|    (Back Tap / Share /   | <============================> |   (Python 3 asyncio daemon)  |
|     Control Center)      |   Bearer Token + RFC1918 ACL   |   - ancs_client.py           |
+--------------------------+                                |   - clipboard_sync.py        |
                                                            |   - http_bridge.py           |
                                                            |   - qr_svg.py                |
                                                            +--------------+---------------+
                                                                           |
                                                    Loopback Long-Poll (127.0.0.1:18765)
                                                                           v
                                                            +------------------------------+
                                                            |   Dynamic Island (Plasmoid)  |
                                                            |   - ContinuityController.qml |
                                                            |   - IslandCompact.qml Pill   |
                                                            |   - Live Tab Continuity Card |
                                                            +------------------------------+
```

---

## Components

### 1. User-Space Daemon (`continuity/`)
Runs cleanly under `systemd --user` (`macos-continuity.service`) with zero external pip dependencies (system `dbus_next`, `aiohttp`, stdlib):

- **`continuity/ancs_protocol.py`**:
  - Implements Apple ANCS UUIDs:
    - Service: `7905F431-B5CE-4E99-A40F-4B1E122D00D0`
    - Notification Source: `9FBF120D-6301-42D9-8C58-25E699A21DBD`
    - Control Point: `69D1D8F3-45E1-49A8-9821-9BBDFDAAD9D9`
    - Data Source: `22EAC6E9-24D6-4BB5-BE44-B36ACE7C7BFB`
  - Parses 8-byte little-endian `NotificationSource` events (`EventID`, `EventFlags`, `CategoryID`, `CategoryCount`, `NotificationUID`).
  - Builds serialized `GetNotificationAttributes (0x00)` commands requesting `AppIdentifier (0x00)`, `Title (0x01, 128)`, `Subtitle (0x02, 128)`, `Message (0x03, 512)`, `Date (0x05)`, and conditionally `PositiveActionLabel (0x06)` / `NegativeActionLabel (0x07)` **only** when `POSITIVE_ACTION (0x08)` or `NEGATIVE_ACTION (0x10)` flags are set.
  - Reassembles multi-packet BLE MTU fragments on `DataSource` into UTF-8 notifications (`AncsDataAssembler`).
  - Encodes `PerformNotificationAction (0x02)` commands to Accept/Decline incoming calls or Dismiss notifications directly back onto iOS.
  - Maps iOS `AppIdentifier` bundle IDs (`com.apple.mobilephone`, `com.apple.MobileSMS`, `vn.com.vng.zalo`, `ph.telegra.Telegraph`, `com.facebook.Messenger`, etc.) to clean display labels & Kirigami icons and detects contextual 4–8 digit OTP verification codes.
- **`continuity/ancs_client.py`**:
  - Registers a `org.bluez.LEAdvertisement1` peripheral advertisement (`SolicitUUIDs = ["7905F431-B5CE-4E99-A40F-4B1E122D00D0"]`) via `org.bluez.LEAdvertisingManager1` so iOS presents **Share System Notifications** under Bluetooth device info (`ⓘ`).
  - Watches BlueZ `ObjectManager` (`InterfacesAdded`, `PropertiesChanged`), subscribes to `NotificationSource` & `DataSource`, serializes `ControlPoint` writes with an `asyncio.Lock` and timeout, reads BLE Battery Level (`00002a19-...`) if available, and optionally forwards non-pre-existing alerts to `org.freedesktop.Notifications`.
- **`continuity/clipboard_sync.py`**:
  - Reads/writes KDE clipboard via `qdbus org.kde.klipper /klipper` with Wayland `wl-copy`/`wl-paste` fallback.
  - Deduplicates rapid echoes via SHA-256 hash tracking and maintains a 5-item synced clipboard ring buffer.
  - Supports isolated `mock_clipboard` mode for sandbox testing (`--mock`).
- **`continuity/qr_svg.py`**:
  - Pure-Python stdlib ISO/IEC 18004 QR code generator (Byte mode, Versions 1–10, GF(256) Reed-Solomon ECC) rendering crisp SVG for `/local/qr.svg` & `/setup`, plus half-block UTF-8 terminal QR output.
- **`continuity/http_bridge.py`**:
  - **Dual-site isolation:**
    1. **Loopback listener (`127.0.0.1:18765`):** Serves `/local/state`, `/local/events?since=<rev>&timeout=25` (zero-CPU `asyncio.Condition` long-poll for QML), `/local/action`, `/local/qr.svg`, `/setup`, and (only under `--mock`) `/local/mock`.
    2. **LAN / Tailscale listener (`0.0.0.0:8765`):** Enforces strict private-network ACL (`127.0.0.0/8`, RFC1918, `100.64.0.0/10` Tailscale CGNAT, link-local, ULA IPv6 -> HTTP `403` otherwise) and 256-bit Bearer token auth (`Authorization: Bearer <token>` or `X-Continuity-Token`, stored with `0600` file permissions). Exposes:
       - `GET /api/v1/health`
       - `POST /api/v1/clipboard` (iPhone → KDE)
       - `GET /api/v1/clipboard` (`text/plain` default for 2-action Apple Shortcuts, or JSON with `?format=json`)
       - `GET /setup` (responsive Apple Shortcuts & Bluetooth ANCS onboarding guide).

---

## Zero-App iPhone Onboarding Flow
1. **Notifications & Calls (ANCS):** Open iPhone *Settings → Bluetooth* → pair with Linux host → tap **`ⓘ`** → turn on **Share System Notifications**.
2. **2-Way Clipboard (Apple Shortcuts):** Scan QR code printed by `./scripts/setup-continuity.sh` (or opened from Dynamic Island **`QR Pair`**) to open `/setup`, copy the LAN endpoint & Bearer token, and add two 2-action Shortcuts (`Send to KDE` & `Paste from KDE`), optionally bound to **Back Tap** or **Action Button**.

---

## Dynamic Island (`com.macosglass.island`) UI Integration
- **Compact Pill (`IslandCompact.qml`):**
  - Highest-priority `"call"` pill (`#30D158` pulsing phone icon + caller name) on incoming iPhone calls.
  - `"continuity_banner"` pill right below Drop/Call for iPhone notifications (showing app icon + title or `OTP` badge) and `"Copied from iPhone"` clipboard sync alerts.
- **`Live` Tab (`LiveActivityModule.qml`):**
  - Keeps the existing 5-tab bar (`[Play | Live | Privacy | Timer | Shelf]`) compact.
  - Adds the **iPhone Continuity** card at the top of `LiveActivityModule`:
    - Offline state: unobtrusive 1-row card with `./scripts/setup-continuity.sh --install` setup button.
    - Online state: iPhone ANCS/Battery badge + `QR Pair` + BLE toggle, active Incoming Call card (`Accept` / `Decline`), 2-way **Universal Clipboard** card (`Copy`, `Push KDE`, `Open URL`), and recent iPhone notification cards with 1-click **`Copy <OTP>`** and ANCS-synced **`Dismiss`**.

