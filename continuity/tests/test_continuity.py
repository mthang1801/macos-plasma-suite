"""Unit & integration tests for KDE <-> iPhone Continuity daemon."""

from __future__ import annotations

import asyncio
import json
from pathlib import Path
import struct
import sys
import unittest
from unittest.mock import AsyncMock, Mock, patch

from aiohttp import ClientSession
from PIL import Image

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(REPO_ROOT))
sys.path.insert(0, str(REPO_ROOT / "plasmoids" / "visualintelligence" / "contents" / "code"))

from continuity import ancs_client, ancs_protocol, kdeconnect_bridge, qr_svg  # noqa: E402
from continuity.clipboard_sync import ClipboardSync  # noqa: E402
from continuity.http_bridge import ContinuityState, HttpBridge, is_allowed_lan_ip  # noqa: E402
import qr_decoder  # noqa: E402


class AncsProtocolTests(unittest.TestCase):
    def test_parse_notification_source(self) -> None:
        raw = struct.pack(
            "<BBBBI",
            ancs_protocol.EVENT_NOTIFICATION_ADDED,
            ancs_protocol.FLAG_IMPORTANT | ancs_protocol.FLAG_POSITIVE_ACTION | ancs_protocol.FLAG_NEGATIVE_ACTION,
            ancs_protocol.CATEGORY_INCOMING_CALL,
            1,
            4242,
        )
        ev = ancs_protocol.parse_notification_source(raw)
        self.assertTrue(ev.is_added)
        self.assertTrue(ev.is_important)
        self.assertTrue(ev.has_positive_action)
        self.assertTrue(ev.has_negative_action)
        self.assertTrue(ev.is_incoming_call)
        self.assertEqual(ev.uid, 4242)

        with self.assertRaises(ValueError):
            ancs_protocol.parse_notification_source(b"\x00\x01")

    def test_get_attributes_conditional_action_labels(self) -> None:
        cmd_plain = ancs_protocol.build_get_attributes_command(99, 0)
        self.assertNotIn(ancs_protocol.ATTR_POSITIVE_ACTION_LABEL, cmd_plain[5:])
        self.assertNotIn(ancs_protocol.ATTR_NEGATIVE_ACTION_LABEL, cmd_plain[5:])

        flags = ancs_protocol.FLAG_POSITIVE_ACTION | ancs_protocol.FLAG_NEGATIVE_ACTION
        cmd_actions = ancs_protocol.build_get_attributes_command(99, flags)
        self.assertEqual(cmd_actions[-2:], bytes([0x06, 0x07]))

    def test_perform_action_packet(self) -> None:
        pkt = ancs_protocol.build_perform_action_command(0x12345678, ancs_protocol.ACTION_NEGATIVE)
        self.assertEqual(pkt, struct.pack("<BIB", 0x02, 0x12345678, 0x01))

    def test_multi_packet_utf8_reassembly(self) -> None:
        uid = 777
        flags = ancs_protocol.FLAG_NEGATIVE_ACTION
        expected = ancs_protocol.expected_attribute_ids(flags)
        assembler = ancs_protocol.AncsDataAssembler()
        assembler.begin_request(uid, expected)

        fields = {
            ancs_protocol.ATTR_APP_IDENTIFIER: "vn.com.vng.zalo".encode("utf-8"),
            ancs_protocol.ATTR_TITLE: "Nguyễn Văn A".encode("utf-8"),
            ancs_protocol.ATTR_SUBTITLE: "Nhóm".encode("utf-8"),
            ancs_protocol.ATTR_MESSAGE: "Mã OTP xác thực của bạn là 593842 nhé!".encode("utf-8"),
            ancs_protocol.ATTR_DATE: b"20261215T152500",
            ancs_protocol.ATTR_NEGATIVE_ACTION_LABEL: "Xoá".encode("utf-8"),
        }
        payload = bytearray(struct.pack("<BI", 0x00, uid))
        for attr_id in expected:
            val = fields[attr_id]
            payload.extend(struct.pack("<BH", attr_id, len(val)))
            payload.extend(val)

        # Slice into small 7-byte BLE packets (splitting multi-byte UTF-8 sequences intentionally)
        parsed = None
        for idx in range(0, len(payload), 7):
            chunk = bytes(payload[idx : idx + 7])
            parsed = assembler.feed(chunk)
            if idx + 7 < len(payload):
                self.assertIsNone(parsed)

        assert parsed is not None
        self.assertEqual(parsed.uid, uid)
        self.assertEqual(parsed.app_identifier, "vn.com.vng.zalo")
        self.assertEqual(parsed.title, "Nguyễn Văn A")
        self.assertEqual(parsed.message, "Mã OTP xác thực của bạn là 593842 nhé!")
        self.assertEqual(parsed.negative_action_label, "Xoá")

    def _parse_texts(self, title: bytes, subtitle: bytes, message: bytes) -> ancs_protocol.ParsedAncsAttributes:
        assembler = ancs_protocol.AncsDataAssembler()
        expected = ancs_protocol.expected_attribute_ids(0)
        assembler.begin_request(5, expected)
        fields = {
            ancs_protocol.ATTR_TITLE: title,
            ancs_protocol.ATTR_SUBTITLE: subtitle,
            ancs_protocol.ATTR_MESSAGE: message,
        }
        payload = bytearray(struct.pack("<BI", 0x00, 5))
        for attr_id in expected:
            val = fields.get(attr_id, b"")
            payload.extend(struct.pack("<BH", attr_id, len(val)))
            payload.extend(val)
        parsed = assembler.feed(bytes(payload))
        assert parsed is not None
        return parsed

    def test_a_field_the_phone_cut_ends_in_an_ellipsis(self) -> None:
        # The phone stops at the bytes asked for, or up to 3 earlier, inside a character.
        for length, cut in [(508, False), (509, True), (510, True), (511, True), (512, True)]:
            with self.subTest(message=length):
                parsed = self._parse_texts(b"t", b"s", b"m" * length)
                self.assertEqual(parsed.message, "m" * length + ("\u2026" if cut else ""))
        for length, cut in [(124, False), (125, True), (128, True)]:
            with self.subTest(title=length):
                parsed = self._parse_texts(b"t" * length, b"s" * length, b"m")
                end = "\u2026" if cut else ""
                self.assertEqual((parsed.title, parsed.subtitle), ("t" * length + end, "s" * length + end))
        self.assertEqual(self._parse_texts(b"t", b"s", b"m" * 200).message, "m" * 200)

    def test_a_character_cut_in_two_gives_way_to_the_ellipsis(self) -> None:
        euro = "\u20ac".encode("utf-8")
        parsed = self._parse_texts(b"t", b"", b"m" * 510 + euro[:2])
        self.assertEqual(parsed.message, "m" * 510 + "\u2026")
        # Once is enough.
        said = "m" * 507 + "\u2026"
        self.assertEqual(self._parse_texts(b"t", b"", said.encode("utf-8")).message, said)

    def test_otp_extraction_and_false_positive_filtering(self) -> None:
        self.assertEqual(
            ancs_protocol.extract_otp_code("VCB Digibank", "Mã OTP xác thực giao dịch là 593842"),
            "593842",
        )
        self.assertEqual(
            ancs_protocol.extract_otp_code("Google", "G-847291 is your Google verification code."),
            "847291",
        )
        self.assertEqual(
            ancs_protocol.extract_otp_code("Security Alert", "Your one-time passcode: 4829"),
            "4829",
        )
        self.assertEqual(
            ancs_protocol.extract_otp_code("Khuyến mãi", "Ngày 15/12/2026 gọi +84901234567 nhận 500000đ"),
            "",
        )

    def test_app_resolution(self) -> None:
        self.assertEqual(ancs_protocol.resolve_ios_app("vn.com.vng.zalo"), ("Zalo", "dialog-messages-symbolic"))
        name, _ = ancs_protocol.resolve_ios_app("com.example.AwesomeReader")
        self.assertEqual(name, "AwesomeReader")

    def test_ancs_advertisement_and_error_matching(self) -> None:
        released = []
        adv = ancs_client.AncsAdvertisementWithTxPower("Thinkbook KDE", on_released=lambda: released.append(True))
        self.assertEqual(adv.adv_type, "peripheral")
        self.assertEqual(adv.solicit_uuids, [ancs_protocol.ANCS_SERVICE_UUID])
        self.assertTrue(adv.discoverable)
        self.assertLessEqual(len(adv.local_name.encode("utf-8")), 8)
        self.assertEqual(adv.tx_power, 0)
        adv.tx_power = -4
        self.assertEqual(adv.tx_power, -4)
        self.assertEqual(adv.includes, [])
        adv.Release()
        self.assertEqual(released, [True])

        self.assertTrue(ancs_client.AncsClient._is_in_progress_error(RuntimeError("In Progress")))
        self.assertTrue(ancs_client.AncsClient._is_in_progress_error(RuntimeError("org.bluez.Error.InProgress")))
        self.assertTrue(ancs_client.AncsClient._is_already_notifying_error(RuntimeError("Already notifying")))
        self.assertFalse(ancs_client.AncsClient._is_in_progress_error(RuntimeError("Not Permitted")))


class AncsSubscriptionTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self) -> None:
        self.client = ancs_client.AncsClient(device_name="Test")
        self.client._devices["/phone"] = {"Connected": True, "ServicesResolved": True}
        self.client._services["/phone/ancs"] = {"UUID": ancs_protocol.ANCS_SERVICE_UUID}
        self.client._chars = {
            "/phone/data": {"UUID": ancs_protocol.ANCS_DATA_SOURCE_UUID, "Notifying": True},
            "/phone/events": {"UUID": ancs_protocol.ANCS_NOTIFICATION_SOURCE_UUID, "Notifying": True},
            "/phone/control": {"UUID": ancs_protocol.ANCS_CONTROL_POINT_UUID},
        }
        self.bus = Mock()
        self.client._bus = self.bus
        self.bus.call = AsyncMock(return_value=Mock(body=[True]))
        self.bus.introspect = AsyncMock()
        self.start_notify = AsyncMock()
        self.bus.get_proxy_object.return_value.get_interface.return_value.call_start_notify = self.start_notify

    async def test_stale_notifying_flag_does_not_skip_subscription(self) -> None:
        await self.client._rescan_ancs_device()
        await self.client._rescan_ancs_device()
        self.assertTrue(self.client._ancs_ready)
        self.assertEqual(self.start_notify.await_count, 2)
        self.assertEqual([c.args[1] for c in self.bus.introspect.await_args_list], ["/phone/data", "/phone/events"])

    async def test_failed_subscription_cannot_report_ready(self) -> None:
        self.start_notify.side_effect = RuntimeError("Not Permitted")
        with patch.object(self.client, "_schedule_rescan") as retry, self.assertLogs("continuity.ancs", "WARNING"):
            await self.client._rescan_ancs_device()
        self.assertFalse(self.client._ancs_ready)
        self.start_notify.assert_awaited_once()
        retry.assert_called_once()


class AncsForwardingTests(unittest.IsolatedAsyncioTestCase):
    async def test_desktop_details_preserve_plain_text_and_iphone_source(self) -> None:
        client = ancs_client.AncsClient(device_name="Test", enable_ble=False)
        client._notify_send = "notify-send"
        event = ancs_protocol.AncsEvent(0, 0, 4, 1, 42)
        for subtitle, message, expected in [
            ("Team", "A < B & C", "Team\nA &lt; B &amp; C"),
            ("Same", "Same", "Same"),
            ("Subtitle only", "", "Subtitle only"),
        ]:
            attrs = ancs_protocol.ParsedAncsAttributes(
                42, "com.apple.MobileSMS", "Alice", subtitle, message, ""
            )
            with self.subTest(message=message), patch.object(
                asyncio, "create_subprocess_exec", return_value=AsyncMock()
            ) as send:
                await client._forward_desktop_notification(event, attrs)
                args = send.await_args.args
                self.assertEqual(args[1:3], ("-a", "iPhone · Messages"))
                self.assertEqual(args[-2:], ("Messages: Alice", expected))

    async def test_the_icon_reaches_a_listener_too(self) -> None:
        # Plasma does not pass a sender's app_icon on to a listener such as the notification history,
        # only the image-path hint.
        client = ancs_client.AncsClient(device_name="Test", enable_ble=False)
        client._notify_send = "notify-send"
        event = ancs_protocol.AncsEvent(0, 0, 4, 1, 42)
        attrs = ancs_protocol.ParsedAncsAttributes(42, "com.apple.MobileSMS", "Alice", "", "Hi", "")
        _, icon = ancs_protocol.resolve_ios_app(attrs.app_identifier, event.category_id)
        with patch.object(asyncio, "create_subprocess_exec", return_value=AsyncMock()) as send:
            await client._forward_desktop_notification(event, attrs)
        args = send.await_args.args
        options = args[1:args.index("--")]
        self.assertEqual(options[options.index("-i") + 1], icon)
        self.assertIn("-h", options)
        self.assertEqual(options[options.index("-h") + 1], f"string:image-path:{icon}")


class QrEncoderTests(unittest.TestCase):
    def test_qr_roundtrip_with_visual_intelligence_decoder(self) -> None:
        for text in (
            "http://192.168.1.50:8765/setup?code=482910",
            "http://100.64.10.12:8765/setup?code=991122",
        ):
            mat = qr_svg.encode_qr_matrix(text)
            n = len(mat)
            scale = 6
            border = 4
            size = (n + border * 2) * scale
            img = Image.new("RGB", (size, size), "white")
            px = img.load()
            for r in range(n):
                for c in range(n):
                    if mat[r][c]:
                        for dy in range(scale):
                            for dx in range(scale):
                                px[(c + border) * scale + dx, (r + border) * scale + dy] = (0, 0, 0)
            hits = qr_decoder.decode_qr_image(img)
            self.assertTrue(hits and hits[0]["raw"] == text, f"Failed QR decode for {text}: {hits}")

        svg = qr_svg.render_svg("http://192.168.1.50:8765/setup?code=482910")
        self.assertIn("<svg ", svg)
        self.assertIn("<path d=", svg)
        term = qr_svg.render_terminal_utf8("http://192.168.1.50:8765/setup?code=482910")
        self.assertTrue(len(term.splitlines()) >= 10)


class LanAclTests(unittest.TestCase):
    def test_private_lan_and_tailscale_allowlist(self) -> None:
        self.assertTrue(is_allowed_lan_ip("127.0.0.1"))
        self.assertTrue(is_allowed_lan_ip("::1"))
        self.assertTrue(is_allowed_lan_ip("192.168.1.44"))
        self.assertTrue(is_allowed_lan_ip("10.0.5.12"))
        self.assertTrue(is_allowed_lan_ip("172.16.0.99"))
        self.assertTrue(is_allowed_lan_ip("100.88.12.34"))  # Tailscale CGNAT
        self.assertTrue(is_allowed_lan_ip("::ffff:192.168.1.9"))
        self.assertTrue(is_allowed_lan_ip("fe80::1%wlan0"))

        self.assertFalse(is_allowed_lan_ip("8.8.8.8"))
        self.assertFalse(is_allowed_lan_ip("1.1.1.1"))
        self.assertFalse(is_allowed_lan_ip("2001:4860:4860::8888"))
        self.assertFalse(is_allowed_lan_ip(""))
        self.assertFalse(is_allowed_lan_ip(None))


class HttpBridgeIntegrationTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self) -> None:
        self.actions: list[tuple[int, bool]] = []
        self.kdc_dismissed: list[tuple[str, str]] = []
        self.kdc_replied: list[tuple[str, str, str]] = []
        self.kdc_muted: list[str] = []
        self.kdc_clipboard_pushed: list[str | None] = []
        self.kdc_ringed: list[str] = []

        self.clip = ClipboardSync(mock_mode=True)
        self.state = ContinuityState(clipboard_sync=self.clip)
        self.state.setup.update(
            {
                "lanIp": "127.0.0.1",
                "pairCode": "654321",
                "token": "test-secret-token-value",
                "deviceName": "TestKDE",
            }
        )

        async def on_ancs_action(uid: int, pos: bool) -> bool:
            self.actions.append((uid, pos))
            return True

        async def on_kdc_dismiss(dev_id: str, ext_id: str) -> bool:
            self.kdc_dismissed.append((dev_id, ext_id))
            return True

        async def on_kdc_reply(dev_id: str, reply_id: str, message: str) -> bool:
            self.kdc_replied.append((dev_id, reply_id, message))
            return True

        async def on_kdc_mute(dev_id: str) -> bool:
            self.kdc_muted.append(dev_id)
            return True

        async def on_kdc_push_clip(text: str | None) -> int:
            self.kdc_clipboard_pushed.append(text)
            return 1

        async def on_kdc_ring(dev_id: str) -> bool:
            self.kdc_ringed.append(dev_id)
            return True

        self.bridge = HttpBridge(
            state=self.state,
            local_port=0,
            lan_port=0,
            mock_mode=True,
            perform_ancs_action=on_ancs_action,
            dismiss_kdeconnect_notification=on_kdc_dismiss,
            reply_kdeconnect_notification=on_kdc_reply,
            mute_kdeconnect_call=on_kdc_mute,
            push_kdeconnect_clipboard=on_kdc_push_clip,
            ring_kdeconnect_device=on_kdc_ring,
        )
        await self.bridge.start()
        self.local_base = f"http://127.0.0.1:{self.bridge.local_port}"
        self.lan_base = f"http://127.0.0.1:{self.bridge.lan_port}"

    async def asyncTearDown(self) -> None:
        await self.bridge.stop()

    async def test_clipboard_auth_roundtrip(self) -> None:
        async with ClientSession() as sess:
            # 1. Health endpoint
            async with sess.get(f"{self.lan_base}/api/v1/health") as resp:
                self.assertEqual(resp.status, 200)
                data = await resp.json()
                self.assertTrue(data["ok"])

            # 2. Unauthorized without Bearer token
            async with sess.post(f"{self.lan_base}/api/v1/clipboard", data="blocked") as resp:
                self.assertEqual(resp.status, 401)

            # 3. Authorized plain-text POST from iPhone shortcut
            headers = {"Authorization": "Bearer test-secret-token-value"}
            async with sess.post(f"{self.lan_base}/api/v1/clipboard", headers=headers, data="Xin chào KDE") as resp:
                self.assertEqual(resp.status, 200)
                body = await resp.json()
                self.assertEqual(body["entry"]["direction"], "from_iphone")

            self.assertEqual(await self.clip.read_kde_clipboard(), "Xin chào KDE")

            # 4. Pull KDE clipboard back to iPhone (plain text default for 2-action Shortcut)
            await self.clip.write_kde_clipboard("https://kde.org/plasma-desktop")
            async with sess.get(f"{self.lan_base}/api/v1/clipboard", headers=headers) as resp:
                self.assertEqual(resp.status, 200)
                self.assertIn("text/plain", resp.headers.get("Content-Type", ""))
                self.assertEqual(await resp.text(), "https://kde.org/plasma-desktop")

            # 5. Flexible iOS Shortcuts auth channels (query ?token=, bare Authorization, double Bearer, X-Continuity-Token)
            for label, url, hdrs in (
                ("query_token", f"{self.lan_base}/api/v1/clipboard?token=test-secret-token-value", {}),
                ("bare_auth", f"{self.lan_base}/api/v1/clipboard", {"Authorization": "test-secret-token-value"}),
                (
                    "double_bearer",
                    f"{self.lan_base}/api/v1/clipboard",
                    {"Authorization": "Bearer Bearer test-secret-token-value"},
                ),
                (
                    "x_header",
                    f"{self.lan_base}/api/v1/clipboard",
                    {"X-Continuity-Token": "  test-secret-token-value  "},
                ),
            ):
                async with sess.post(url, headers=hdrs, data=f"payload-{label}") as resp:
                    self.assertEqual(resp.status, 200, f"Expected 200 for {label}")
                async with sess.get(url, headers=hdrs) as resp:
                    self.assertEqual(resp.status, 200, f"Expected 200 GET for {label}")
                    self.assertEqual(await resp.text(), f"payload-{label}")

            # 6. Wrong token must still be rejected on every channel
            for bad_url, bad_hdrs in (
                (f"{self.lan_base}/api/v1/clipboard?token=wrong", {}),
                (f"{self.lan_base}/api/v1/clipboard", {"Authorization": "Bearer wrong"}),
                (f"{self.lan_base}/api/v1/clipboard", {"X-Continuity-Token": "wrong"}),
            ):
                async with sess.post(bad_url, headers=bad_hdrs, data="nope") as resp:
                    self.assertEqual(resp.status, 401)

            # 7. Setup endpoint requires pairing code on LAN and serves custom clipboard box + 1-tap Shortcut URL
            async with sess.get(f"{self.lan_base}/setup") as resp:
                self.assertEqual(resp.status, 401)
            async with sess.get(f"{self.lan_base}/setup?code=654321") as resp:
                self.assertEqual(resp.status, 200)
                html_doc = await resp.text()
                self.assertIn("Bearer test-secret-token-value", html_doc)
                self.assertIn('id="clipInput"', html_doc)
                self.assertIn("sendCustomClipboard()", html_doc)
                self.assertIn('document.execCommand("copy")', html_doc)
                self.assertIn("/api/v1/clipboard?token=test-secret-token-value", html_doc)

    async def test_long_poll_events_and_actions(self) -> None:
        async with ClientSession() as sess:
            async with sess.get(f"{self.local_base}/local/state") as resp:
                self.assertEqual(resp.status, 200)
                init_state = await resp.json()
                since_rev = init_state["rev"]

            # Start long-poll concurrently
            poll_task = asyncio.create_task(
                sess.get(f"{self.local_base}/local/events?since={since_rev}&timeout=5").__aenter__()
            )
            await asyncio.sleep(0.08)

            # Inject mock incoming call + OTP SMS via /local/mock
            async with sess.post(
                f"{self.local_base}/local/mock",
                json={"kind": "call", "uid": 5001, "caller": "Nguyễn Văn A"},
            ) as resp:
                self.assertEqual(resp.status, 200)

            poll_resp = await asyncio.wait_for(poll_task, timeout=2.0)
            try:
                self.assertEqual(poll_resp.status, 200)
                payload = await poll_resp.json()
                self.assertGreater(payload["rev"], since_rev)
                self.assertTrue(payload["hasIncomingCall"])
                self.assertEqual(payload["incomingCall"]["caller"], "Nguyễn Văn A")
            finally:
                await poll_resp.release()

            # Accept call triggers ANCS negative/positive callback and clears incoming call
            async with sess.post(
                f"{self.local_base}/local/action",
                json={"action": "accept_call", "uid": 5001},
            ) as resp:
                self.assertEqual(resp.status, 200)
            self.assertEqual(self.actions, [(5001, True)])

            async with sess.get(f"{self.local_base}/local/qr.svg") as resp:
                self.assertEqual(resp.status, 200)
                svg_txt = await resp.text()
                self.assertIn("<svg ", svg_txt)

    async def test_android_kdeconnect_unified_flow(self) -> None:
        # Pure helper checks
        uid_kdc = kdeconnect_bridge.make_kdeconnect_uid("pixel9", "notif_42")
        self.assertGreaterEqual(uid_kdc, kdeconnect_bridge.KDECONNECT_UID_BASE)
        self.assertEqual(kdeconnect_bridge.resolve_android_app_icon("Zalo"), "dialog-messages-symbolic")
        self.assertEqual(kdeconnect_bridge.resolve_android_app_icon("Gmail"), "mail-unread-symbolic")

        async with ClientSession() as sess:
            # 1. Connect mock Android phone via KDE Connect
            async with sess.post(
                f"{self.local_base}/local/mock",
                json={"kind": "android", "deviceId": "pixel_9_id", "name": "Pixel 9", "battery": 84, "charging": True},
            ) as resp:
                self.assertEqual(resp.status, 200)

            # 2. Push Android notification with OTP and inline replyId
            async with sess.post(
                f"{self.local_base}/local/mock",
                json={
                    "kind": "android_notification",
                    "deviceId": "pixel_9_id",
                    "deviceName": "Pixel 9",
                    "externalId": "zalo_99",
                    "appName": "Zalo",
                    "title": "Minh",
                    "message": "Mã OTP đăng nhập của bạn là 739201",
                    "replyId": "reply_uuid_99",
                },
            ) as resp:
                self.assertEqual(resp.status, 200)
                notif_uid = (await resp.json())["uid"]

            async with sess.get(f"{self.local_base}/local/state") as resp:
                snap = await resp.json()
                self.assertTrue(snap["kdeconnect"]["connected"])
                self.assertEqual(snap["kdeconnect"]["name"], "Pixel 9")
                self.assertEqual(snap["kdeconnect"]["battery"], 84)
                self.assertTrue(snap["kdeconnect"]["charging"])
                self.assertEqual(len(snap["notifications"]), 1)
                self.assertEqual(snap["notifications"][0]["source"], "kdeconnect")
                self.assertEqual(snap["notifications"][0]["otp"], "739201")
                self.assertEqual(snap["notifications"][0]["replyId"], "reply_uuid_99")

            # 3. Inline quick reply to Android notification
            async with sess.post(
                f"{self.local_base}/local/action",
                json={"action": "reply_notification", "uid": notif_uid, "message": "Ok cảm ơn bạn!"},
            ) as resp:
                self.assertEqual(resp.status, 200)
                self.assertTrue((await resp.json())["ok"])
            self.assertEqual(self.kdc_replied, [("pixel_9_id", "reply_uuid_99", "Ok cảm ơn bạn!")])

            # 4. Dismiss Android notification routes to KDE Connect (not ANCS)
            async with sess.post(
                f"{self.local_base}/local/action",
                json={"action": "dismiss_notification", "uid": notif_uid},
            ) as resp:
                self.assertEqual(resp.status, 200)
            self.assertEqual(self.kdc_dismissed, [("pixel_9_id", "zalo_99")])
            self.assertEqual(self.actions, [])

            # 5. Android incoming call -> decline_call routes to KDE Connect mute
            async with sess.post(
                f"{self.local_base}/local/mock",
                json={"kind": "android_call", "deviceId": "pixel_9_id", "caller": "Chị Lan"},
            ) as resp:
                self.assertEqual(resp.status, 200)
                call_uid = (await resp.json())["uid"]

            async with sess.post(
                f"{self.local_base}/local/action",
                json={"action": "decline_call", "uid": call_uid},
            ) as resp:
                self.assertEqual(resp.status, 200)
            self.assertEqual(self.kdc_muted, ["pixel_9_id"])

            # 6. Push KDE clipboard also fans out to KDE Connect Android
            async with sess.post(
                f"{self.local_base}/local/action",
                json={"action": "push_kde_clipboard", "text": "Hello Android & iPhone"},
            ) as resp:
                self.assertEqual(resp.status, 200)
                body = await resp.json()
                self.assertEqual(body["kdeconnectPushed"], 1)
            self.assertEqual(self.kdc_clipboard_pushed, ["Hello Android & iPhone"])

            # 7. Ring / Find Phone
            async with sess.post(
                f"{self.local_base}/local/action",
                json={"action": "ring_device", "deviceId": "pixel_9_id"},
            ) as resp:
                self.assertEqual(resp.status, 200)
                self.assertTrue((await resp.json())["ok"])
            self.assertEqual(self.kdc_ringed, ["pixel_9_id"])


if __name__ == "__main__":
    unittest.main()

