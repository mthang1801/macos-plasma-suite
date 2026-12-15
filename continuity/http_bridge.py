"""Dual-site aiohttp HTTP bridge: loopback QML long-poll API + LAN/Tailscale iPhone Shortcuts API."""

from __future__ import annotations

import asyncio
import hmac
import html
import ipaddress
import json
import logging
import secrets
import time
from typing import Any, Awaitable, Callable
from urllib.parse import quote

from aiohttp import web

from .ancs_protocol import (
    AncsEvent,
    ParsedAncsAttributes,
    extract_otp_code,
    resolve_ios_app,
)
from .clipboard_sync import ClipboardSync
from .qr_svg import render_svg

LOG = logging.getLogger("continuity.http")


def is_allowed_lan_ip(raw_remote: str | None) -> bool:
    """Allow only loopback, RFC1918 private LAN, Tailscale (100.64.0.0/10), link-local, or ULA IPv6."""
    if not raw_remote:
        return False
    cleaned = str(raw_remote).split("%", 1)[0].strip()
    if cleaned.startswith("[") and cleaned.endswith("]"):
        cleaned = cleaned[1:-1]
    try:
        addr = ipaddress.ip_address(cleaned)
    except ValueError:
        return False

    if isinstance(addr, ipaddress.IPv6Address) and addr.ipv4_mapped:
        addr = addr.ipv4_mapped

    if addr.is_loopback or addr.is_private or addr.is_link_local:
        return True
    if isinstance(addr, ipaddress.IPv4Address):
        tailscale_net = ipaddress.ip_network("100.64.0.0/10")
        return addr in tailscale_net
    return False


class ContinuityState:
    """Thread/task-safe observable Continuity state with asyncio.Condition for instant QML long-polling."""

    MAX_NOTIFICATIONS = 12

    def __init__(self, *, clipboard_sync: ClipboardSync) -> None:
        self.clipboard_sync = clipboard_sync
        self.rev = 1
        self._cond = asyncio.Condition()
        self._banner_seq = 0

        self.iphone: dict[str, Any] = {
            "connected": False,
            "name": "",
            "address": "",
            "battery": -1,
            "ancsReady": False,
            "bleAdvertising": False,
            "lastError": "",
        }
        self.kdeconnect: dict[str, Any] = {
            "available": False,
            "connected": False,
            "name": "",
            "deviceId": "",
            "battery": -1,
            "charging": False,
            "clipboardAutoSync": False,
            "hasFindMyPhone": False,
            "connectedCount": 0,
            "pairedCount": 0,
            "devices": [],
            "lastError": "",
        }
        self.incoming_call: dict[str, Any] | None = None
        self.notifications: list[dict[str, Any]] = []
        self.last_banner: dict[str, Any] | None = None
        self.setup: dict[str, Any] = {
            "lanIp": "127.0.0.1",
            "lanUrl": "",
            "mdnsUrl": "",
            "setupUrl": "",
            "localSetupUrl": "",
            "qrSvgUrl": "",
            "pairCode": "",
            "token": "",
            "deviceName": "KDE Desktop",
            "lanPort": 8765,
            "localPort": 18765,
        }

    def snapshot(self) -> dict[str, Any]:
        return {
            "rev": self.rev,
            "daemonOnline": True,
            "iphone": dict(self.iphone),
            "kdeconnect": dict(self.kdeconnect),
            "incomingCall": dict(self.incoming_call) if self.incoming_call else None,
            "hasIncomingCall": self.incoming_call is not None,
            "notifications": list(self.notifications),
            "unreadCount": len(self.notifications),
            "clipboard": self.clipboard_sync.history_dicts(),
            "latestClipboard": self.clipboard_sync.latest_dict(),
            "setup": dict(self.setup),
            "lastBanner": dict(self.last_banner) if self.last_banner else None,
        }

    async def _bump(self) -> None:
        async with self._cond:
            self.rev += 1
            self._cond.notify_all()

    async def wait_for_change(self, since: int, timeout: float) -> dict[str, Any]:
        clamped = max(1.0, min(30.0, float(timeout)))
        async with self._cond:
            if self.rev <= since:
                try:
                    await asyncio.wait_for(self._cond.wait_for(lambda: self.rev > since), timeout=clamped)
                except asyncio.TimeoutError:
                    pass
            return self.snapshot()

    def _set_banner(
        self,
        *,
        kind: str,
        icon: str,
        title: str,
        subtitle: str = "",
        accent: str = "#0A84FF",
        otp: str = "",
        uid: int = 0,
    ) -> None:
        self._banner_seq += 1
        self.last_banner = {
            "id": self._banner_seq,
            "kind": kind,
            "icon": icon,
            "title": title,
            "subtitle": subtitle,
            "accent": accent,
            "otp": otp,
            "uid": uid,
            "timestamp": time.time(),
        }

    async def update_iphone_status(self, status: dict[str, Any]) -> None:
        was_connected = bool(self.iphone.get("connected"))
        now_connected = bool(status.get("connected"))
        self.iphone.update(status)
        if not was_connected and now_connected:
            name = self.iphone.get("name") or "iPhone"
            bat = int(self.iphone.get("battery", -1))
            sub = f"ANCS Ready · {bat}%" if bat >= 0 else "ANCS Active"
            self._set_banner(
                kind="connected",
                icon="smartphone-symbolic",
                title=f"{name} Connected",
                subtitle=sub,
                accent="#30D158",
            )
        await self._bump()

    async def update_kdeconnect_status(self, status: dict[str, Any]) -> None:
        was_connected = bool(self.kdeconnect.get("connected"))
        now_connected = bool(status.get("connected"))
        prev_snapshot = dict(self.kdeconnect)
        self.kdeconnect.update(status)
        if not was_connected and now_connected:
            name = str(self.kdeconnect.get("name") or "Android")
            bat = int(self.kdeconnect.get("battery", -1))
            sub = f"KDE Connect · {bat}%" if bat >= 0 else "KDE Connect Active"
            self._set_banner(
                kind="connected",
                icon="smartphone-symbolic",
                title=f"{name} Connected",
                subtitle=sub,
                accent="#30D158",
            )
        if self.kdeconnect != prev_snapshot:
            await self._bump()

    async def record_kdeconnect_notification(self, payload: dict[str, Any]) -> None:
        uid = int(payload.get("uid") or 0)
        app_name = str(payload.get("appName") or payload.get("deviceName") or "Android")
        title = str(payload.get("title") or app_name)
        message = str(payload.get("message") or "")
        icon = str(payload.get("icon") or "preferences-desktop-notification-symbolic")
        silent = bool(payload.get("silent", False))
        pre_existing = bool(payload.get("preExisting", False))
        device_id = str(payload.get("deviceId") or "")
        device_name = str(payload.get("deviceName") or "Android")
        external_id = str(payload.get("externalId") or "")
        reply_id = str(payload.get("replyId") or "")
        dismissable = bool(payload.get("dismissable", True))
        otp = extract_otp_code(title, message)
        now = time.time()

        item = {
            "uid": uid,
            "source": "kdeconnect",
            "deviceId": device_id,
            "deviceName": device_name,
            "externalId": external_id,
            "appId": app_name,
            "appName": app_name,
            "icon": icon,
            "category": "kdeconnect",
            "title": title,
            "subtitle": "",
            "message": message,
            "otp": otp,
            "important": bool(otp),
            "silent": silent,
            "dismissable": dismissable,
            "replyId": reply_id,
            "hasPositive": bool(reply_id),
            "hasNegative": dismissable,
            "positiveLabel": "Reply" if reply_id else "",
            "negativeLabel": "Dismiss",
            "timestamp": now,
        }

        self.notifications = [
            n for n in self.notifications
            if int(n.get("uid", -1)) != uid
            and not (
                n.get("source") == "kdeconnect"
                and n.get("deviceId") == device_id
                and n.get("externalId") == external_id
            )
        ]
        self.notifications.insert(0, item)
        del self.notifications[self.MAX_NOTIFICATIONS :]

        if not pre_existing and not silent:
            accent = "#30D158" if otp else "#0A84FF"
            banner_title = f"OTP {otp} · {app_name}" if otp else f"{app_name}: {title}"
            self._set_banner(
                kind="otp" if otp else "notification",
                icon=icon,
                title=banner_title,
                subtitle=message or device_name,
                accent=accent,
                otp=otp,
                uid=uid,
            )
        await self._bump()

    async def remove_kdeconnect_notification(self, device_id: str, external_id: str, uid: int) -> None:
        before = len(self.notifications)
        self.notifications = [
            n for n in self.notifications
            if int(n.get("uid", -1)) != int(uid)
            and not (
                n.get("source") == "kdeconnect"
                and n.get("deviceId") == device_id
                and n.get("externalId") == external_id
            )
        ]
        if len(self.notifications) != before:
            await self._bump()

    async def set_kdeconnect_call(self, call_info: dict[str, Any] | None) -> None:
        if call_info is None:
            if self.incoming_call and self.incoming_call.get("source") == "kdeconnect":
                self.incoming_call = None
                await self._bump()
            return
        now = time.time()
        caller = str(call_info.get("caller") or "Incoming Call")
        subtitle = str(call_info.get("subtitle") or "Android Call")
        uid = int(call_info.get("uid") or 0)
        self.incoming_call = {
            "uid": uid,
            "source": "kdeconnect",
            "deviceId": str(call_info.get("deviceId") or ""),
            "deviceName": str(call_info.get("deviceName") or "Android"),
            "caller": caller,
            "subtitle": subtitle,
            "hasPositive": bool(call_info.get("hasPositive", False)),
            "hasNegative": bool(call_info.get("hasNegative", True)),
            "positiveLabel": str(call_info.get("positiveLabel") or ""),
            "negativeLabel": str(call_info.get("negativeLabel") or "Mute"),
            "timestamp": now,
        }
        self._set_banner(
            kind="call",
            icon="call-start-symbolic",
            title=caller,
            subtitle=subtitle,
            accent="#30D158",
            uid=uid,
        )
        await self._bump()

    async def record_ancs_notification(
        self,
        *,
        uid: int,
        category_id: int,
        category_name: str,
        app_id: str,
        title: str,
        subtitle: str,
        message: str,
        important: bool = False,
        silent: bool = False,
        pre_existing: bool = False,
        has_positive: bool = False,
        has_negative: bool = True,
        positive_label: str = "",
        negative_label: str = "",
    ) -> None:
        app_name, icon = resolve_ios_app(app_id, category_id)
        now = time.time()

        if category_name == "incoming_call" or category_id == 1:
            caller = title or subtitle or app_name or "Incoming Call"
            self.incoming_call = {
                "uid": int(uid),
                "source": "ancs",
                "deviceId": "",
                "deviceName": str(self.iphone.get("name") or "iPhone"),
                "caller": caller,
                "subtitle": message or subtitle or "iPhone Call",
                "hasPositive": bool(has_positive),
                "hasNegative": bool(has_negative),
                "positiveLabel": positive_label or "Accept",
                "negativeLabel": negative_label or "Decline",
                "timestamp": now,
            }
            self._set_banner(
                kind="call",
                icon="call-start-symbolic",
                title=caller,
                subtitle=message or "iPhone Call",
                accent="#30D158",
                uid=int(uid),
            )
            await self._bump()
            return

        otp = extract_otp_code(title, f"{subtitle} {message}".strip())
        item = {
            "uid": int(uid),
            "source": "ancs",
            "deviceId": "",
            "deviceName": str(self.iphone.get("name") or "iPhone"),
            "externalId": "",
            "appId": app_id,
            "appName": app_name,
            "icon": icon,
            "category": category_name,
            "title": title or app_name,
            "subtitle": subtitle,
            "message": message,
            "otp": otp,
            "important": bool(important),
            "silent": bool(silent),
            "dismissable": True,
            "replyId": "",
            "hasPositive": bool(has_positive),
            "hasNegative": bool(has_negative),
            "positiveLabel": positive_label or "Open",
            "negativeLabel": negative_label or "Dismiss",
            "timestamp": now,
        }

        self.notifications = [n for n in self.notifications if int(n.get("uid", -1)) != int(uid)]
        self.notifications.insert(0, item)
        del self.notifications[self.MAX_NOTIFICATIONS :]

        if not pre_existing and not silent:
            accent = "#30D158" if otp else ("#FF9F0A" if important else "#0A84FF")
            banner_title = f"OTP {otp} · {app_name}" if otp else f"{app_name}: {item['title']}"
            self._set_banner(
                kind="otp" if otp else "notification",
                icon=icon,
                title=banner_title,
                subtitle=message or subtitle,
                accent=accent,
                otp=otp,
                uid=int(uid),
            )
        await self._bump()

    async def handle_ancs_event(self, ev: AncsEvent, attrs: ParsedAncsAttributes) -> None:
        await self.record_ancs_notification(
            uid=ev.uid,
            category_id=ev.category_id,
            category_name=ev.category_name,
            app_id=attrs.app_identifier,
            title=attrs.title,
            subtitle=attrs.subtitle,
            message=attrs.message,
            important=ev.is_important,
            silent=ev.is_silent,
            pre_existing=ev.is_pre_existing,
            has_positive=ev.has_positive_action,
            has_negative=ev.has_negative_action,
            positive_label=attrs.positive_action_label,
            negative_label=attrs.negative_action_label,
        )

    async def remove_uid(self, uid: int) -> None:
        changed = False
        if self.incoming_call and int(self.incoming_call.get("uid", -1)) == int(uid):
            self.incoming_call = None
            changed = True
        before = len(self.notifications)
        self.notifications = [n for n in self.notifications if int(n.get("uid", -1)) != int(uid)]
        if len(self.notifications) != before:
            changed = True
        if changed:
            await self._bump()

    async def clear_notifications(self) -> None:
        self.notifications = []
        self.incoming_call = None
        await self._bump()

    async def dismiss_banner(self) -> None:
        if self.last_banner is not None:
            self.last_banner = None
            await self._bump()

    async def push_clipboard_from_iphone(self, text: str, source: str = "iPhone") -> dict[str, Any]:
        entry, is_dup = await self.clipboard_sync.receive_from_iphone(text, source=source)
        if not is_dup:
            self._set_banner(
                kind="clipboard",
                icon="edit-copy-symbolic",
                title="Copied from iPhone",
                subtitle=entry.preview,
                accent="#0A84FF",
            )
        await self._bump()
        return entry.to_dict()

    async def push_clipboard_from_kde(self, explicit_text: str | None = None) -> dict[str, Any]:
        entry = await self.clipboard_sync.stage_from_kde(explicit_text=explicit_text)
        self._set_banner(
            kind="clipboard_sent",
            icon="edit-copy-symbolic",
            title="Staged for iPhone",
            subtitle=entry.preview,
            accent="#64D2FF",
        )
        await self._bump()
        return entry.to_dict()


class HttpBridge:
    """Runs isolated Loopback (/local/*) and LAN (/api/v1/*) HTTP servers."""

    def __init__(
        self,
        *,
        state: ContinuityState,
        local_port: int = 18765,
        lan_port: int = 8765,
        mock_mode: bool = False,
        perform_ancs_action: Callable[[int, bool], Awaitable[bool]] | None = None,
        toggle_ble_adv: Callable[[bool], Awaitable[bool]] | None = None,
        rotate_credentials: Callable[[bool], Awaitable[None]] | None = None,
        dismiss_kdeconnect_notification: Callable[[str, str], Awaitable[bool]] | None = None,
        reply_kdeconnect_notification: Callable[[str, str, str], Awaitable[bool]] | None = None,
        mute_kdeconnect_call: Callable[[str], Awaitable[bool]] | None = None,
        push_kdeconnect_clipboard: Callable[[str | None], Awaitable[int]] | None = None,
        ring_kdeconnect_device: Callable[[str], Awaitable[bool]] | None = None,
    ) -> None:
        self.state = state
        self.local_port = local_port
        self.lan_port = lan_port
        self.mock_mode = mock_mode
        self._perform_ancs_action = perform_ancs_action
        self._toggle_ble_adv = toggle_ble_adv
        self._rotate_credentials = rotate_credentials
        self._dismiss_kdeconnect_notification = dismiss_kdeconnect_notification
        self._reply_kdeconnect_notification = reply_kdeconnect_notification
        self._mute_kdeconnect_call = mute_kdeconnect_call
        self._push_kdeconnect_clipboard = push_kdeconnect_clipboard
        self._ring_kdeconnect_device = ring_kdeconnect_device

        self._local_runner: web.AppRunner | None = None
        self._lan_runner: web.AppRunner | None = None

    async def start(self) -> None:
        local_app = web.Application()
        local_app.router.add_get("/local/state", self._handle_local_state)
        local_app.router.add_get("/local/events", self._handle_local_events)
        local_app.router.add_post("/local/action", self._handle_local_action)
        local_app.router.add_get("/local/qr.svg", self._handle_qr_svg)
        local_app.router.add_get("/setup", self._handle_local_setup_html)
        local_app.router.add_post("/api/v1/clipboard", self._handle_lan_post_clipboard)
        local_app.router.add_get("/api/v1/clipboard", self._handle_lan_get_clipboard)
        if self.mock_mode:
            local_app.router.add_post("/local/mock", self._handle_local_mock)

        self._local_runner = web.AppRunner(local_app, access_log=None)
        await self._local_runner.setup()
        local_site = web.TCPSite(self._local_runner, "127.0.0.1", self.local_port)
        await local_site.start()
        self.local_port = local_site._server.sockets[0].getsockname()[1]  # type: ignore[union-attr]
        self.state.setup["localPort"] = self.local_port

        lan_app = web.Application(middlewares=[self._lan_acl_middleware])
        lan_app.router.add_get("/api/v1/health", self._handle_lan_health)
        lan_app.router.add_post("/api/v1/clipboard", self._handle_lan_post_clipboard)
        lan_app.router.add_get("/api/v1/clipboard", self._handle_lan_get_clipboard)
        lan_app.router.add_get("/setup", self._handle_lan_setup_html)
        lan_app.router.add_get("/setup/qr.svg", self._handle_lan_qr_svg)

        self._lan_runner = web.AppRunner(lan_app, access_log=None)
        await self._lan_runner.setup()
        lan_site = web.TCPSite(self._lan_runner, "0.0.0.0", self.lan_port)
        await lan_site.start()
        self.lan_port = lan_site._server.sockets[0].getsockname()[1]  # type: ignore[union-attr]
        self.state.setup["lanPort"] = self.lan_port
        self._refresh_urls()

    async def stop(self) -> None:
        for runner in (self._lan_runner, self._local_runner):
            if runner:
                await runner.cleanup()
        self._lan_runner = None
        self._local_runner = None

    def _refresh_urls(self) -> None:
        lan_ip = self.state.setup.get("lanIp") or "127.0.0.1"
        pair_code = self.state.setup.get("pairCode") or ""
        host_base = f"http://{lan_ip}:{self.lan_port}"
        self.state.setup["lanUrl"] = host_base
        self.state.setup["setupUrl"] = f"{host_base}/setup?code={pair_code}"
        self.state.setup["localSetupUrl"] = f"http://127.0.0.1:{self.local_port}/setup"
        self.state.setup["qrSvgUrl"] = f"http://127.0.0.1:{self.local_port}/local/qr.svg"

    @web.middleware
    async def _lan_acl_middleware(self, request: web.Request, handler) -> web.StreamResponse:
        if not is_allowed_lan_ip(request.remote):
            raise web.HTTPForbidden(text="Forbidden: LAN / Tailscale network required")
        return await handler(request)

    @staticmethod
    def _extract_auth_candidates(request: web.Request) -> tuple[list[str], dict[str, bool]]:
        candidates: list[str] = []
        meta = {"auth_header": False, "x_token": False, "query_token": False}

        for k, v in request.headers.items():
            key = k.strip().lower()
            if key == "authorization":
                meta["auth_header"] = True
                val = v.strip()
                # Accept standard "Bearer <token>", accidental "Bearer Bearer <token>", or bare "<token>".
                while val.lower().startswith("bearer "):
                    val = val[7:].strip()
                if val:
                    candidates.append(val)
            elif key == "x-continuity-token":
                meta["x_token"] = True
                val = v.strip()
                if val:
                    candidates.append(val)

        q_tok = request.query.get("token", "").strip()
        if q_tok:
            meta["query_token"] = True
            candidates.append(q_tok)

        return candidates, meta

    def _check_bearer_token(self, request: web.Request, *, log_failure: bool = False) -> bool:
        expected = str(self.state.setup.get("token") or "")
        if not expected:
            return False
        candidates, meta = self._extract_auth_candidates(request)
        for candidate in candidates:
            if hmac.compare_digest(candidate, expected):
                return True
        if log_failure:
            LOG.warning(
                "Unauthorized %s %s from %s (auth_header=%s, x_token=%s, query_token=%s, candidates=%d)",
                request.method,
                request.path,
                request.remote,
                meta["auth_header"],
                meta["x_token"],
                meta["query_token"],
                len(candidates),
            )
        return False

    def _check_lan_setup_auth(self, request: web.Request) -> bool:
        if self._check_bearer_token(request):
            return True
        expected_code = str(self.state.setup.get("pairCode") or "")
        code = request.query.get("code", "").strip()
        return bool(expected_code and code and hmac.compare_digest(code, expected_code))

    # --- Loopback Handlers ---

    async def _handle_local_state(self, request: web.Request) -> web.Response:
        return web.json_response(self.state.snapshot())

    async def _handle_local_events(self, request: web.Request) -> web.Response:
        try:
            since = int(request.query.get("since", "0"))
        except ValueError:
            since = 0
        try:
            timeout = float(request.query.get("timeout", "20"))
        except ValueError:
            timeout = 20.0
        snap = await self.state.wait_for_change(since, timeout)
        return web.json_response(snap)

    async def _handle_local_action(self, request: web.Request) -> web.Response:
        try:
            body = await request.json()
        except Exception:
            return web.json_response({"ok": False, "error": "Invalid JSON"}, status=400)

        action = str(body.get("action") or "").strip()
        uid = int(body.get("uid") or 0)

        if action == "accept_call":
            if self._perform_ancs_action and uid:
                await self._perform_ancs_action(uid, True)
            if self.state.incoming_call:
                call_uid = int(self.state.incoming_call.get("uid", 0))
                if not uid or call_uid == uid:
                    self.state.incoming_call = None
                    await self.state._bump()
            return web.json_response({"ok": True})

        if action == "decline_call":
            call_obj = self.state.incoming_call or {}
            if call_obj.get("source") == "kdeconnect":
                if self._mute_kdeconnect_call:
                    await self._mute_kdeconnect_call(str(call_obj.get("deviceId") or ""))
            elif self._perform_ancs_action and uid:
                await self._perform_ancs_action(uid, False)
            await self.state.remove_uid(uid or int(call_obj.get("uid", 0)))
            return web.json_response({"ok": True})

        if action == "dismiss_notification":
            target_notif = next(
                (n for n in self.state.notifications if int(n.get("uid", -1)) == uid),
                None,
            )
            if target_notif and target_notif.get("source") == "kdeconnect":
                if self._dismiss_kdeconnect_notification:
                    await self._dismiss_kdeconnect_notification(
                        str(target_notif.get("deviceId") or ""),
                        str(target_notif.get("externalId") or ""),
                    )
            elif self._perform_ancs_action and uid:
                await self._perform_ancs_action(uid, False)
            await self.state.remove_uid(uid)
            return web.json_response({"ok": True})

        if action == "reply_notification":
            message = str(body.get("message") or "").strip()
            device_id = str(body.get("deviceId") or "")
            reply_id = str(body.get("replyId") or "")
            if (not device_id or not reply_id) and uid:
                target_notif = next(
                    (n for n in self.state.notifications if int(n.get("uid", -1)) == uid),
                    None,
                )
                if target_notif:
                    device_id = device_id or str(target_notif.get("deviceId") or "")
                    reply_id = reply_id or str(target_notif.get("replyId") or "")
            if not message or not device_id or not reply_id:
                return web.json_response({"ok": False, "error": "Missing reply parameters"}, status=400)
            ok = False
            if self._reply_kdeconnect_notification:
                ok = await self._reply_kdeconnect_notification(device_id, reply_id, message)
            return web.json_response({"ok": ok})

        if action == "ring_device":
            device_id = str(body.get("deviceId") or "")
            ok = False
            if self._ring_kdeconnect_device:
                ok = await self._ring_kdeconnect_device(device_id)
            return web.json_response({"ok": ok})

        if action == "open_kdeconnect":
            import shutil

            for cmd in (["kdeconnect-app"], ["kcmshell6", "kcm_kdeconnect"]):
                if shutil.which(cmd[0]):
                    try:
                        await asyncio.create_subprocess_exec(
                            *cmd,
                            stdout=asyncio.subprocess.DEVNULL,
                            stderr=asyncio.subprocess.DEVNULL,
                            start_new_session=True,
                        )
                        return web.json_response({"ok": True, "launched": cmd[0]})
                    except Exception:
                        pass
            return web.json_response({"ok": False, "error": "KDE Connect UI not found"}, status=404)

        if action == "clear_notifications":
            await self.state.clear_notifications()
            return web.json_response({"ok": True})

        if action == "dismiss_banner":
            await self.state.dismiss_banner()
            return web.json_response({"ok": True})

        if action == "copy_text":
            text = str(body.get("text") or "")
            if text:
                await self.state.clipboard_sync.write_kde_clipboard(text)
            return web.json_response({"ok": True})

        if action == "push_kde_clipboard":
            explicit = body.get("text")
            try:
                entry = await self.state.push_clipboard_from_kde(
                    explicit_text=str(explicit) if explicit is not None else None
                )
                kdc_pushed = 0
                if self._push_kdeconnect_clipboard:
                    kdc_pushed = await self._push_kdeconnect_clipboard(str(entry.get("text") or ""))
                return web.json_response({"ok": True, "entry": entry, "kdeconnectPushed": kdc_pushed})
            except ValueError as exc:
                return web.json_response({"ok": False, "error": str(exc)}, status=400)

        if action == "toggle_ble_adv":
            if self._toggle_ble_adv:
                want = not bool(self.state.iphone.get("bleAdvertising"))
                enabled = await self._toggle_ble_adv(want)
                return web.json_response({"ok": True, "bleAdvertising": enabled})
            return web.json_response({"ok": False, "error": "BLE controller inactive"}, status=503)

        if action == "rotate_pair_code":
            if self._rotate_credentials:
                await self._rotate_credentials(bool(body.get("rotateToken")))
                self._refresh_urls()
                await self.state._bump()
            return web.json_response({"ok": True, "setup": self.state.setup})

        return web.json_response({"ok": False, "error": f"Unknown action: {action}"}, status=400)

    async def _handle_qr_svg(self, request: web.Request) -> web.Response:
        self._refresh_urls()
        svg = render_svg(self.state.setup["setupUrl"], module_px=6, border=3)
        return web.Response(text=svg, content_type="image/svg+xml")

    async def _handle_local_setup_html(self, request: web.Request) -> web.Response:
        self._refresh_urls()
        return web.Response(text=self._build_setup_html(is_local=True), content_type="text/html")

    async def _handle_local_mock(self, request: web.Request) -> web.Response:
        try:
            body = await request.json()
        except Exception:
            return web.json_response({"ok": False, "error": "Invalid JSON"}, status=400)

        kind = str(body.get("kind") or "").strip()
        if kind == "iphone":
            await self.state.update_iphone_status(
                {
                    "connected": bool(body.get("connected", True)),
                    "name": str(body.get("name") or "iPhone"),
                    "address": str(body.get("address") or "AA:BB:CC:DD:EE:FF"),
                    "battery": int(body.get("battery", 85)),
                    "ancsReady": bool(body.get("ancsReady", True)),
                }
            )
            return web.json_response({"ok": True, "rev": self.state.rev})

        if kind in ("android", "kdeconnect"):
            dev_id = str(body.get("deviceId") or "mock_android_01")
            dev_name = str(body.get("name") or "Pixel 9")
            connected = bool(body.get("connected", True))
            battery = int(body.get("battery", 82))
            charging = bool(body.get("charging", False))
            await self.state.update_kdeconnect_status(
                {
                    "available": True,
                    "connected": connected,
                    "name": dev_name if connected else "",
                    "deviceId": dev_id if connected else "",
                    "battery": battery if connected else -1,
                    "charging": charging if connected else False,
                    "clipboardAutoSync": bool(body.get("clipboardAutoSync", True)) if connected else False,
                    "hasFindMyPhone": bool(body.get("hasFindMyPhone", True)) if connected else False,
                    "connectedCount": 1 if connected else 0,
                    "pairedCount": 1,
                    "devices": [
                        {
                            "id": dev_id,
                            "name": dev_name,
                            "type": "phone",
                            "connected": connected,
                            "battery": battery,
                            "charging": charging,
                            "clipboardAutoSync": bool(body.get("clipboardAutoSync", True)),
                            "hasFindMyPhone": bool(body.get("hasFindMyPhone", True)),
                        }
                    ],
                    "lastError": "",
                }
            )
            return web.json_response({"ok": True, "rev": self.state.rev})

        if kind == "android_notification":
            uid = int(body.get("uid") or (0x1_0000_0000 + secrets.randbelow(900000) + 1000))
            await self.state.record_kdeconnect_notification(
                {
                    "uid": uid,
                    "deviceId": str(body.get("deviceId") or "mock_android_01"),
                    "deviceName": str(body.get("deviceName") or "Pixel 9"),
                    "externalId": str(body.get("externalId") or f"kdc-{uid}"),
                    "appName": str(body.get("appName") or "Zalo"),
                    "icon": str(body.get("icon") or "dialog-messages-symbolic"),
                    "title": str(body.get("title") or "Android"),
                    "message": str(body.get("message") or ""),
                    "replyId": str(body.get("replyId") or ""),
                    "dismissable": bool(body.get("dismissable", True)),
                    "silent": bool(body.get("silent", False)),
                    "preExisting": bool(body.get("preExisting", False)),
                }
            )
            return web.json_response({"ok": True, "uid": uid, "rev": self.state.rev})

        if kind == "android_call":
            uid = int(body.get("uid") or (0x1_0000_0000 + secrets.randbelow(900000) + 1000))
            await self.state.set_kdeconnect_call(
                {
                    "uid": uid,
                    "deviceId": str(body.get("deviceId") or "mock_android_01"),
                    "deviceName": str(body.get("deviceName") or "Pixel 9"),
                    "caller": str(body.get("caller") or "Android Caller"),
                    "subtitle": str(body.get("subtitle") or "Pixel 9 Call"),
                    "hasPositive": False,
                    "hasNegative": True,
                    "negativeLabel": str(body.get("negativeLabel") or "Mute"),
                }
            )
            return web.json_response({"ok": True, "uid": uid, "rev": self.state.rev})

        if kind == "notification":
            uid = int(body.get("uid") or secrets.randbelow(900000) + 1000)
            await self.state.record_ancs_notification(
                uid=uid,
                category_id=int(body.get("categoryId", 4)),
                category_name=str(body.get("category") or "social"),
                app_id=str(body.get("appId") or "com.apple.MobileSMS"),
                title=str(body.get("title") or "Messages"),
                subtitle=str(body.get("subtitle") or ""),
                message=str(body.get("message") or ""),
                important=bool(body.get("important", False)),
                silent=bool(body.get("silent", False)),
                pre_existing=bool(body.get("preExisting", False)),
                has_positive=bool(body.get("hasPositive", False)),
                has_negative=bool(body.get("hasNegative", True)),
                positive_label=str(body.get("positiveLabel") or ""),
                negative_label=str(body.get("negativeLabel") or ""),
            )
            return web.json_response({"ok": True, "uid": uid, "rev": self.state.rev})

        if kind == "call":
            uid = int(body.get("uid") or secrets.randbelow(900000) + 1000)
            await self.state.record_ancs_notification(
                uid=uid,
                category_id=1,
                category_name="incoming_call",
                app_id="com.apple.mobilephone",
                title=str(body.get("caller") or "iPhone Caller"),
                subtitle=str(body.get("subtitle") or "Mobile"),
                message=str(body.get("message") or "Incoming Call"),
                important=True,
                has_positive=True,
                has_negative=True,
                positive_label=str(body.get("positiveLabel") or "Accept"),
                negative_label=str(body.get("negativeLabel") or "Decline"),
            )
            return web.json_response({"ok": True, "uid": uid, "rev": self.state.rev})

        if kind == "remove":
            await self.state.remove_uid(int(body.get("uid") or 0))
            return web.json_response({"ok": True, "rev": self.state.rev})

        if kind == "clipboard":
            entry = await self.state.push_clipboard_from_iphone(
                str(body.get("text") or ""),
                source=str(body.get("source") or "iPhone"),
            )
            return web.json_response({"ok": True, "entry": entry, "rev": self.state.rev})

        if kind == "clear":
            await self.state.clear_notifications()
            return web.json_response({"ok": True, "rev": self.state.rev})

        return web.json_response({"ok": False, "error": f"Unknown mock kind: {kind}"}, status=400)

    # --- LAN / Tailscale iPhone Handlers ---

    async def _handle_lan_health(self, request: web.Request) -> web.Response:
        return web.json_response(
            {
                "ok": True,
                "host": self.state.setup.get("deviceName", "KDE Desktop"),
                "version": "1.0.0",
            }
        )

    async def _handle_lan_post_clipboard(self, request: web.Request) -> web.Response:
        if not self._check_bearer_token(request, log_failure=True):
            return web.json_response({"ok": False, "error": "Unauthorized"}, status=401)

        raw = await request.read()
        if len(raw) > ClipboardSync.MAX_TEXT_BYTES:
            return web.json_response({"ok": False, "error": "Payload too large"}, status=413)

        ctype = request.headers.get("Content-Type", "").lower()
        source = "iPhone"
        text = raw.decode("utf-8", errors="replace")
        if "application/json" in ctype or text.lstrip().startswith("{"):
            try:
                parsed = json.loads(text)
                if isinstance(parsed, dict) and "text" in parsed:
                    text = str(parsed.get("text") or "")
                    source = str(parsed.get("source") or "iPhone")
            except Exception:
                pass

        try:
            entry = await self.state.push_clipboard_from_iphone(text, source=source)
        except ValueError as exc:
            return web.json_response({"ok": False, "error": str(exc)}, status=400)

        return web.json_response({"ok": True, "entry": entry})

    async def _handle_lan_get_clipboard(self, request: web.Request) -> web.Response:
        if not self._check_bearer_token(request, log_failure=True):
            return web.json_response({"ok": False, "error": "Unauthorized"}, status=401)

        text, entry = await self.state.clipboard_sync.pull_for_iphone()
        await self.state._bump()
        want_json = request.query.get("format") == "json" or (
            "application/json" in request.headers.get("Accept", "").lower()
        )
        if want_json:
            return web.json_response({"ok": True, "text": text, "entry": entry.to_dict() if entry else None})
        return web.Response(text=text, content_type="text/plain")

    async def _handle_lan_qr_svg(self, request: web.Request) -> web.Response:
        if not self._check_lan_setup_auth(request):
            return web.Response(text="Unauthorized", status=401)
        self._refresh_urls()
        svg = render_svg(self.state.setup["setupUrl"], module_px=6, border=3)
        return web.Response(text=svg, content_type="image/svg+xml")

    async def _handle_lan_setup_html(self, request: web.Request) -> web.Response:
        if not self._check_lan_setup_auth(request):
            return web.Response(
                text=(
                    "<!doctype html><html><body style='font-family:sans-serif;padding:2rem;'>"
                    "<h2>Pairing Code Required</h2>"
                    "<p>Open this page by scanning the QR code from Dynamic Island or running "
                    "<code>./scripts/setup-continuity.sh --qr</code>.</p></body></html>"
                ),
                content_type="text/html",
                status=401,
            )
        self._refresh_urls()
        return web.Response(text=self._build_setup_html(is_local=False), content_type="text/html")

    def _build_setup_html(self, *, is_local: bool) -> str:
        s = self.state.setup
        raw_lan_url = str(s.get("lanUrl") or "")
        raw_mdns_url = str(s.get("mdnsUrl") or "")
        raw_token = str(s.get("token") or "")
        raw_setup_url = str(s.get("setupUrl") or "")
        host_name = html.escape(str(s.get("deviceName") or "KDE Desktop"))

        tok_q = quote(raw_token, safe="")
        primary_base = raw_mdns_url or raw_lan_url
        primary_clip_api = f"{primary_base}/api/v1/clipboard"
        primary_shortcut_url = f"{primary_clip_api}?token={tok_q}"
        lan_clip_api = f"{raw_lan_url}/api/v1/clipboard"
        lan_shortcut_url = f"{lan_clip_api}?token={tok_q}"

        setup_url_esc = html.escape(raw_setup_url)
        token_esc = html.escape(raw_token)
        primary_clip_esc = html.escape(primary_clip_api)
        primary_shortcut_esc = html.escape(primary_shortcut_url)
        lan_shortcut_esc = html.escape(lan_shortcut_url)
        lan_clip_esc = html.escape(lan_clip_api)
        has_distinct_lan = bool(raw_mdns_url and raw_lan_url and raw_mdns_url != raw_lan_url)

        qr_svg = render_svg(raw_setup_url, module_px=6, border=3) if is_local else ""
        qr_block = (
            f'<div class="qr-card">{qr_svg}<p class="hint">Quét mã QR bằng Camera iPhone (cùng Wi-Fi) để mở nhanh trang này trên iPhone.</p>'
            f'<p class="mono small">{setup_url_esc}</p></div>'
            if is_local
            else '<p class="badge">✓ Đã kết nối bảo mật với KDE Desktop</p>'
            '<p class="hint">Mẹo: Bấm nút Chia sẻ (Share) của Safari → <strong>Thêm vào MH chính</strong> để mở nhanh như ứng dụng gửi Clipboard.</p>'
        )

        lan_shortcut_btn = (
            '<button class="sec" onclick="copyText(LAN_SHORTCUT_URL, this)">Copy URL dự phòng (IP LAN)</button>'
            if has_distinct_lan
            else ""
        )
        lan_api_line = (
            f'<div class="hint">URL dự phòng (IP LAN):</div><div id="lanUrlBox" class="mono">{lan_clip_esc}</div>'
            if has_distinct_lan
            else ""
        )

        js_token = json.dumps(raw_token).replace("</", "<\\/")
        js_primary_shortcut = json.dumps(primary_shortcut_url).replace("</", "<\\/")
        js_lan_shortcut = json.dumps(lan_shortcut_url).replace("</", "<\\/")

        return f"""<!doctype html>
<html lang="vi">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="apple-mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-title" content="KDE Clipboard">
<title>iPhone Continuity · {host_name}</title>
<style>
  :root {{ color-scheme: dark light; --bg: #0c111d; --card: rgba(255,255,255,0.07); --border: rgba(255,255,255,0.16); --fg: #f3f6fc; --muted: #9fb0cc; --accent: #0A84FF; --green: #30D158; --red: #FF453A; }}
  @media (prefers-color-scheme: light) {{ :root {{ --bg: #edf3fb; --card: rgba(255,255,255,0.86); --border: rgba(10,20,40,0.12); --fg: #0f172a; --muted: #475569; }} }}
  * {{ box-sizing: border-box; }}
  body {{ margin: 0; padding: 18px; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Inter", sans-serif; background: radial-gradient(circle at top, rgba(10,132,255,0.22), transparent 55%), var(--bg); color: var(--fg); line-height: 1.5; }}
  .wrap {{ max-width: 720px; margin: 0 auto; display: grid; gap: 16px; }}
  .card {{ background: var(--card); border: 1px solid var(--border); border-radius: 18px; padding: 18px 20px; backdrop-filter: blur(18px); }}
  h1 {{ margin: 0 0 6px; font-size: 22px; }}
  h2 {{ margin: 0 0 10px; font-size: 16px; }}
  .hint {{ color: var(--muted); font-size: 13px; margin: 6px 0 0; }}
  .mono {{ font-family: ui-monospace, "SF Mono", monospace; background: rgba(127,127,127,0.14); padding: 9px 11px; border-radius: 10px; word-break: break-all; font-size: 12.5px; -webkit-user-select: all; user-select: all; }}
  .small {{ font-size: 11px; }}
  .row {{ display: flex; flex-wrap: wrap; gap: 8px; margin-top: 10px; align-items: center; }}
  textarea {{ width: 100%; min-height: 88px; resize: vertical; border-radius: 12px; border: 1px solid var(--border); background: rgba(127,127,127,0.12); color: var(--fg); padding: 10px 12px; font-family: inherit; font-size: 16px; line-height: 1.45; }}
  textarea:focus {{ outline: 2px solid var(--accent); border-color: transparent; }}
  button {{ cursor: pointer; border: 0; border-radius: 999px; padding: 10px 15px; font-weight: 600; font-size: 13.5px; background: var(--accent); color: #fff; -webkit-tap-highlight-color: transparent; }}
  button.sec {{ background: rgba(127,127,127,0.22); color: var(--fg); }}
  button.ghost {{ background: transparent; border: 1px solid var(--border); color: var(--muted); }}
  .qr-card {{ text-align: center; }}
  .qr-card svg {{ max-width: 220px; height: auto; border-radius: 14px; box-shadow: 0 10px 30px rgba(0,0,0,0.28); }}
  .badge {{ display: inline-block; padding: 4px 10px; border-radius: 999px; background: rgba(48,209,88,0.18); color: var(--green); font-weight: 600; font-size: 12px; }}
  .status {{ margin: 10px 0 0; font-size: 13px; font-weight: 600; min-height: 20px; }}
  .status.ok {{ color: var(--green); }}
  .status.err {{ color: var(--red); }}
  .clip-out {{ display: none; margin-top: 12px; padding-top: 12px; border-top: 1px solid var(--border); }}
  .clip-out.show {{ display: block; }}
  pre.clip-pre {{ margin: 6px 0 0; white-space: pre-wrap; word-break: break-word; max-height: 180px; overflow: auto; }}
  ol {{ margin: 8px 0 0; padding-left: 20px; }}
  li {{ margin-bottom: 7px; }}
  details {{ margin-top: 14px; padding-top: 10px; border-top: 1px solid var(--border); }}
  summary {{ cursor: pointer; font-weight: 600; font-size: 13.5px; color: var(--muted); }}
</style>
</head>
<body>
<div class="wrap">
  <div class="card">
    <h1>Phone Continuity · {host_name}</h1>
    <p class="hint">Đồng bộ <strong>iPhone</strong> (Bluetooth ANCS + Shortcuts/Web, không cần app thứ 3) và <strong>Android</strong> (KDE Connect tự động 100%) trực tiếp lên Dynamic Island.</p>
    {qr_block}
  </div>

  <div class="card">
    <h2>1. Gửi / Nhận Clipboard ngay trên trình duyệt</h2>
    <textarea id="clipInput" placeholder="Dán hoặc nhập văn bản, đường link, mã code từ iPhone để gửi thẳng lên KDE Linux..."></textarea>
    <div class="row">
      <button id="sendBtn" onclick="sendCustomClipboard()">Gửi lên KDE</button>
      <button class="sec" onclick="pullFromKde()">Lấy từ KDE</button>
      <button class="ghost" onclick="clearInput()">Xoá ô</button>
    </div>
    <p id="statusMsg" class="status"></p>
    <div id="kdeClipWrap" class="clip-out">
      <div class="hint">Nội dung Clipboard hiện tại trên KDE:</div>
      <pre id="kdeClipBox" class="mono clip-pre"></pre>
      <div class="row">
        <button class="sec" onclick="copyEl('kdeClipBox', this)">Copy về iPhone</button>
      </div>
    </div>
  </div>

  <div class="card">
    <h2>2. Phím tắt Apple Shortcuts &amp; Gõ 2 chạm (Back Tap)</h2>
    <p class="hint"><strong>Cách nhanh nhất (không cần nhập Tiêu đề / Header, tránh lỗi Unauthorized):</strong> chỉ cần dán 1 đường link đã kèm mã bảo mật dưới đây.</p>
    <div class="hint">URL Phím tắt 1 chạm ({'ưu tiên mDNS' if raw_mdns_url else 'LAN'}):</div>
    <div id="shortcutUrlBox" class="mono">{primary_shortcut_esc}</div>
    <div class="row">
      <button onclick="copyText(PRIMARY_SHORTCUT_URL, this)">Copy URL Phím tắt</button>
      {lan_shortcut_btn}
    </div>
    <ol>
      <li><strong>Tạo phím tắt <code>Send to KDE</code> (gọn 1 tác vụ, không bị tự nối nhầm URL):</strong> Mở app <strong>Phím tắt (Shortcuts)</strong> → bấm <strong>+</strong> → đặt tên <code>Send to KDE</code> → chỉ cần thêm tác vụ <em>Lấy nội dung của URL</em> → chạm vào chữ <code>URL</code> và dán <strong>URL Phím tắt</strong> vừa copy → bấm mũi tên <strong>&gt;</strong> → <strong>Phương thức:</strong> <code>POST</code> → <strong>Yêu cầu nội dung:</strong> chọn <strong>Tệp</strong> → chạm ô <strong>Tệp</strong> chọn biến <strong>Bảng ghi nhớ</strong> (Clipboard). <em>(Để trống phần Tiêu đề! Có thể thêm tác vụ <strong>Rung thiết bị</strong> ở cuối để rung nhẹ xác nhận thay vì hiện JSON.)</em></li>
      <li><strong>Tạo phím tắt <code>Paste from KDE</code>:</strong> Bấm <strong>+</strong> → đặt tên <code>Paste from KDE</code> → thêm tác vụ <em>Lấy nội dung của URL</em> → dán cùng <strong>URL Phím tắt</strong> (giữ <strong>Phương thức:</strong> <code>GET</code>) → thêm tác vụ <em>Sao chép vào bảng nhớ tạm</em> → <em>(tuỳ chọn)</em> thêm <em>Rung thiết bị</em>.</li>
      <li><strong>Gán Chạm mặt sau (Back Tap):</strong> Sau khi đã lưu 2 phím tắt trên → vào <em>Cài đặt → Trợ năng → Cảm ứng → Chạm mặt sau</em> → kéo xuống cuối trang (nhóm <strong>Phím tắt</strong>) → gán <strong>Chạm 2 lần</strong> = <code>Send to KDE</code>, <strong>Chạm 3 lần</strong> = <code>Paste from KDE</code>.</li>
    </ol>

    <details>
      <summary>Tuỳ chọn nâng cao: Dùng Header Authorization riêng</summary>
      <div class="hint">URL API (không kèm token):</div>
      <div id="urlBox" class="mono">{primary_clip_esc}</div>
      {lan_api_line}
      <div class="hint">Giá trị Tiêu đề <code>Authorization</code> (dán nguyên văn, KHÔNG gõ thêm chữ Bearer):</div>
      <div id="hdrBox" class="mono">Bearer {token_esc}</div>
      <div class="hint">Hoặc chỉ riêng Token (dùng cho Header <code>X-Continuity-Token</code>):</div>
      <div id="tokBox" class="mono">{token_esc}</div>
      <div class="row">
        <button class="sec" onclick="copyEl('urlBox', this)">Copy URL</button>
        <button class="sec" onclick="copyEl('hdrBox', this)">Copy Bearer Value</button>
        <button class="sec" onclick="copyEl('tokBox', this)">Copy Token</button>
      </div>
    </details>
  </div>

  <div class="card">
    <h2>3. Thông báo, OTP &amp; Cuộc gọi iPhone (Bluetooth ANCS — chạy ngầm 100%)</h2>
    <ol>
      <li>Trên iPhone: mở <strong>Cài đặt → Bluetooth</strong> và ghép đôi với <strong>{host_name}</strong>.</li>
      <li>Chạm biểu tượng <strong>ⓘ</strong> cạnh tên <strong>{host_name}</strong> → bật <strong>Chia sẻ thông báo hệ thống (Share System Notifications)</strong>.</li>
      <li>Xong! Các lần sau chỉ cần ở gần máy là tự nối lại qua Bluetooth.</li>
    </ol>
  </div>

  <div class="card">
    <h2>4. Đồng bộ Android (KDE Connect — tự động 100%, không cần Shortcut)</h2>
    <ol>
      <li>Trên điện thoại Android: cài ứng dụng <strong>KDE Connect</strong> (Google Play / F-Droid) và kết nối cùng Wi-Fi với <strong>{host_name}</strong>.</li>
      <li>Ghép đôi 1 lần trên KDE Connect (bấm nút <strong>KDE Connect</strong> trong Dynamic Island → tab <em>Live</em>).</li>
      <li>Clipboard 2 chiều, Thông báo + tách mã <strong>OTP 1 chạm</strong>, <strong>Trả lời nhanh / Xoá</strong>, Cuộc gọi đến (<strong>Mute</strong>), Pin/Sạc &amp; <strong>Tìm điện thoại (Ring)</strong> sẽ tự đồng bộ lên Dynamic Island! <em>(Không cần cài app vẫn dùng ngay mục 1 ở trên bằng Chrome.)</em></li>
    </ol>
  </div>
</div>
<script>
const API_URL = "/api/v1/clipboard";
const TOKEN = {js_token};
const PRIMARY_SHORTCUT_URL = {js_primary_shortcut};
const LAN_SHORTCUT_URL = {js_lan_shortcut};

function setStatus(msg, isErr) {{
  const el = document.getElementById("statusMsg");
  el.textContent = msg;
  el.className = "status " + (isErr ? "err" : "ok");
}}

function fallbackCopy(txt) {{
  const ta = document.createElement("textarea");
  ta.value = txt;
  ta.style.position = "fixed";
  ta.style.top = "0";
  ta.style.left = "-9999px";
  ta.style.opacity = "0";
  ta.style.fontSize = "16px";
  ta.setAttribute("aria-hidden", "true");
  document.body.appendChild(ta);
  ta.focus();
  ta.select();
  ta.setSelectionRange(0, txt.length);
  let ok = false;
  try {{ ok = document.execCommand("copy"); }} catch (_) {{ ok = false; }}
  document.body.removeChild(ta);
  return ok;
}}

async function copyText(txt, btn) {{
  let ok = false;
  if (navigator.clipboard && window.isSecureContext) {{
    try {{
      await navigator.clipboard.writeText(txt);
      ok = true;
    }} catch (_) {{
      ok = false;
    }}
  }}
  if (!ok) {{
    ok = fallbackCopy(txt);
  }}
  if (btn) {{
    const old = btn.dataset.origLabel || btn.textContent;
    btn.dataset.origLabel = old;
    btn.textContent = ok ? "✓ Đã Copy!" : "Chạm giữ ô trên để Copy";
    setTimeout(() => {{ btn.textContent = old; }}, 1600);
  }}
  return ok;
}}

function copyEl(id, btn) {{
  const el = document.getElementById(id);
  const txt = (el ? el.textContent : "").trim();
  if (!txt) return;
  copyText(txt, btn);
}}

function clearInput() {{
  const ta = document.getElementById("clipInput");
  ta.value = "";
  ta.focus();
  setStatus("", false);
}}

async function sendCustomClipboard() {{
  const ta = document.getElementById("clipInput");
  const text = ta.value;
  if (!text || !text.trim()) {{
    setStatus("Hãy dán hoặc nhập nội dung vào ô phía trên trước khi gửi.", true);
    ta.focus();
    return;
  }}
  const btn = document.getElementById("sendBtn");
  btn.disabled = true;
  try {{
    const r = await fetch(API_URL, {{
      method: "POST",
      headers: {{ "Authorization": "Bearer " + TOKEN, "Content-Type": "text/plain; charset=utf-8" }},
      body: text
    }});
    if (r.ok) {{
      setStatus("✓ Đã gửi lên KDE! Nhấn Ctrl+V trên máy tính hoặc xem ở Dynamic Island.", false);
    }} else {{
      const errTxt = await r.text();
      setStatus("Lỗi gửi (" + r.status + "): " + errTxt, true);
    }}
  }} catch (e) {{
    setStatus("Không kết nối được tới KDE: " + e, true);
  }} finally {{
    btn.disabled = false;
  }}
}}

async function pullFromKde() {{
  try {{
    const r = await fetch(API_URL, {{ headers: {{ "Authorization": "Bearer " + TOKEN }} }});
    if (!r.ok) {{
      setStatus("Lỗi lấy Clipboard (" + r.status + ")", true);
      return;
    }}
    const t = await r.text();
    const wrap = document.getElementById("kdeClipWrap");
    const box = document.getElementById("kdeClipBox");
    box.textContent = t || "(Clipboard trên KDE đang trống)";
    wrap.classList.add("show");
    setStatus(t ? "✓ Đã lấy Clipboard từ KDE." : "Clipboard trên KDE hiện đang trống.", false);
  }} catch (e) {{
    setStatus("Không kết nối được tới KDE: " + e, true);
  }}
}}
</script>
</body>
</html>"""

