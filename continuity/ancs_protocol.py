"""Apple Notification Center Service (ANCS) binary protocol codec and OTP parser."""

from __future__ import annotations

from dataclasses import dataclass
import re
import struct

# Official Apple ANCS 128-bit GATT UUIDs
ANCS_SERVICE_UUID = "7905f431-b5ce-4e99-a40f-4b1e122d00d0"
ANCS_NOTIFICATION_SOURCE_UUID = "9fbf120d-6301-42d9-8c58-25e699a21dbd"
ANCS_CONTROL_POINT_UUID = "69d1d8f3-45e1-49a8-9821-9bbdfdaad9d9"
ANCS_DATA_SOURCE_UUID = "22eac6e9-24d6-4bb5-be44-b36ace7c7bfb"
BATTERY_LEVEL_UUID = "00002a19-0000-1000-8000-00805f9b34fb"

# EventIDs
EVENT_NOTIFICATION_ADDED = 0
EVENT_NOTIFICATION_MODIFIED = 1
EVENT_NOTIFICATION_REMOVED = 2

# EventFlags
FLAG_SILENT = 0x01
FLAG_IMPORTANT = 0x02
FLAG_PRE_EXISTING = 0x04
FLAG_POSITIVE_ACTION = 0x08
FLAG_NEGATIVE_ACTION = 0x10

# CategoryIDs
CATEGORY_OTHER = 0
CATEGORY_INCOMING_CALL = 1
CATEGORY_MISSED_CALL = 2
CATEGORY_VOICEMAIL = 3
CATEGORY_SOCIAL = 4
CATEGORY_SCHEDULE = 5
CATEGORY_EMAIL = 6
CATEGORY_NEWS = 7
CATEGORY_HEALTH_AND_FITNESS = 8
CATEGORY_BUSINESS_AND_FINANCE = 9
CATEGORY_LOCATION = 10
CATEGORY_ENTERTAINMENT = 11

# CommandIDs
CMD_GET_NOTIFICATION_ATTRIBUTES = 0x00
CMD_GET_APP_ATTRIBUTES = 0x01
CMD_PERFORM_NOTIFICATION_ACTION = 0x02

# NotificationAttributeIDs
ATTR_APP_IDENTIFIER = 0x00
ATTR_TITLE = 0x01
ATTR_SUBTITLE = 0x02
ATTR_MESSAGE = 0x03
ATTR_MESSAGE_SIZE = 0x04
ATTR_DATE = 0x05
ATTR_POSITIVE_ACTION_LABEL = 0x06
ATTR_NEGATIVE_ACTION_LABEL = 0x07

# ActionIDs
ACTION_POSITIVE = 0x00
ACTION_NEGATIVE = 0x01

CATEGORY_NAMES: dict[int, str] = {
    CATEGORY_OTHER: "other",
    CATEGORY_INCOMING_CALL: "incoming_call",
    CATEGORY_MISSED_CALL: "missed_call",
    CATEGORY_VOICEMAIL: "voicemail",
    CATEGORY_SOCIAL: "social",
    CATEGORY_SCHEDULE: "schedule",
    CATEGORY_EMAIL: "email",
    CATEGORY_NEWS: "news",
    CATEGORY_HEALTH_AND_FITNESS: "health",
    CATEGORY_BUSINESS_AND_FINANCE: "finance",
    CATEGORY_LOCATION: "location",
    CATEGORY_ENTERTAINMENT: "entertainment",
}

_IOS_BUNDLE_MAP: dict[str, tuple[str, str]] = {
    "com.apple.mobilephone": ("Phone", "call-start-symbolic"),
    "com.apple.MobileSMS": ("Messages", "mail-message-new-symbolic"),
    "com.apple.facetime": ("FaceTime", "camera-video-symbolic"),
    "com.apple.mobilemail": ("Mail", "mail-unread-symbolic"),
    "com.apple.mobilecal": ("Calendar", "view-calendar-symbolic"),
    "com.apple.reminders": ("Reminders", "view-task-symbolic"),
    "vn.com.vng.zalo": ("Zalo", "dialog-messages-symbolic"),
    "ph.telegra.Telegraph": ("Telegram", "telegram-symbolic"),
    "org.telegram.Telegram": ("Telegram", "telegram-symbolic"),
    "com.facebook.Messenger": ("Messenger", "dialog-messages-symbolic"),
    "com.facebook.Facebook": ("Facebook", "internet-chat-symbolic"),
    "net.whatsapp.WhatsApp": ("WhatsApp", "dialog-messages-symbolic"),
    "com.google.Gmail": ("Gmail", "mail-unread-symbolic"),
    "com.microsoft.Office.Outlook": ("Outlook", "mail-unread-symbolic"),
    "com.hammerandchisel.discord": ("Discord", "internet-chat-symbolic"),
    "com.tinyspeck.chatlyio": ("Slack", "internet-chat-symbolic"),
    "com.burbn.instagram": ("Instagram", "emblem-photos-symbolic"),
    "com.atebits.Tweetie2": ("X", "internet-chat-symbolic"),
    "com.viber": ("Viber", "call-start-symbolic"),
    "com.vietcombank.VCBDigibank": ("VCB Digibank", "wallet-open-symbolic"),
    "com.vnpay.Techcombank": ("Techcombank", "wallet-open-symbolic"),
    "vn.mbbank.mobile": ("MB Bank", "wallet-open-symbolic"),
    "com.mservice.momotransfer": ("MoMo", "wallet-open-symbolic"),
}

_OTP_CONTEXT_RE = re.compile(
    r"(?:\botp\b|\b2fa\b|\bpin\b|\bcode\b|\bpasscode\b|\bverification\b|\bverify\b|"
    r"\bsecurity\b|\blogin\b|one[- ]time|\bm[aã]\b|x[aá]c th[uự]c|x[aá]c minh|"
    r"[đd][aă]ng nh[aậ]p|g-\d)",
    re.IGNORECASE,
)
_OTP_LABELED_RE = re.compile(
    r"(?:\botp\b|\bm[aã]\s*(?:otp|x[aá]c\s*(?:th[uự]c|minh|nh[aậ]n)|pin|code)?\b|"
    r"\b(?:verification|security|login|auth|pass)\s*code\b|\bpasscode\b|\bcode\b)"
    r"[^\d]{0,24}(?<!\d)(\d{4,8})(?!\d)",
    re.IGNORECASE,
)
_OTP_DASH_RE = re.compile(r"\bG-(\d{4,8})\b", re.IGNORECASE)
_OTP_NUMBER_RE = re.compile(r"(?<!\d)(\d{4,8})(?!\d)")


@dataclass(frozen=True)
class AncsEvent:
    event_id: int
    event_flags: int
    category_id: int
    category_count: int
    uid: int

    @property
    def is_added(self) -> bool:
        return self.event_id == EVENT_NOTIFICATION_ADDED

    @property
    def is_modified(self) -> bool:
        return self.event_id == EVENT_NOTIFICATION_MODIFIED

    @property
    def is_removed(self) -> bool:
        return self.event_id == EVENT_NOTIFICATION_REMOVED

    @property
    def is_silent(self) -> bool:
        return bool(self.event_flags & FLAG_SILENT)

    @property
    def is_important(self) -> bool:
        return bool(self.event_flags & FLAG_IMPORTANT)

    @property
    def is_pre_existing(self) -> bool:
        return bool(self.event_flags & FLAG_PRE_EXISTING)

    @property
    def has_positive_action(self) -> bool:
        return bool(self.event_flags & FLAG_POSITIVE_ACTION)

    @property
    def has_negative_action(self) -> bool:
        return bool(self.event_flags & FLAG_NEGATIVE_ACTION)

    @property
    def is_incoming_call(self) -> bool:
        return self.category_id == CATEGORY_INCOMING_CALL

    @property
    def category_name(self) -> str:
        return CATEGORY_NAMES.get(self.category_id, "other")


@dataclass(frozen=True)
class ParsedAncsAttributes:
    uid: int
    app_identifier: str
    title: str
    subtitle: str
    message: str
    date: str
    positive_action_label: str = ""
    negative_action_label: str = ""


def parse_notification_source(data: bytes) -> AncsEvent:
    """Parse an 8-byte ANCS NotificationSource packet."""
    if len(data) != 8:
        raise ValueError(f"ANCS NotificationSource must be 8 bytes, got {len(data)}")
    event_id, event_flags, category_id, category_count, uid = struct.unpack("<BBBBI", data)
    return AncsEvent(
        event_id=event_id,
        event_flags=event_flags,
        category_id=category_id,
        category_count=category_count,
        uid=uid,
    )


def expected_attribute_ids(flags: int) -> list[int]:
    """Return ordered list of AttributeIDs requested for the given EventFlags."""
    attrs = [
        ATTR_APP_IDENTIFIER,
        ATTR_TITLE,
        ATTR_SUBTITLE,
        ATTR_MESSAGE,
        ATTR_DATE,
    ]
    if flags & FLAG_POSITIVE_ACTION:
        attrs.append(ATTR_POSITIVE_ACTION_LABEL)
    if flags & FLAG_NEGATIVE_ACTION:
        attrs.append(ATTR_NEGATIVE_ACTION_LABEL)
    return attrs


# The bytes asked for of each text. The phone cuts there, or up to 3 earlier inside a character.
_TEXT_LIMITS = {ATTR_TITLE: 128, ATTR_SUBTITLE: 128, ATTR_MESSAGE: 512}


def build_get_attributes_command(uid: int, flags: int) -> bytes:
    """Build ANCS GetNotificationAttributes request packet.

    Apple ANCS drops or errors if PositiveActionLabel/NegativeActionLabel are requested
    when the corresponding EventFlag bit is clear, so those IDs are included conditionally.
    """
    buf = bytearray(struct.pack("<BI", CMD_GET_NOTIFICATION_ATTRIBUTES, uid))
    buf.append(ATTR_APP_IDENTIFIER)
    for attr_id, limit in _TEXT_LIMITS.items():
        buf.extend(struct.pack("<BH", attr_id, limit))
    buf.append(ATTR_DATE)
    if flags & FLAG_POSITIVE_ACTION:
        buf.append(ATTR_POSITIVE_ACTION_LABEL)
    if flags & FLAG_NEGATIVE_ACTION:
        buf.append(ATTR_NEGATIVE_ACTION_LABEL)
    return bytes(buf)


def build_perform_action_command(uid: int, action_id: int) -> bytes:
    """Build ANCS PerformNotificationAction packet."""
    return struct.pack("<BIB", CMD_PERFORM_NOTIFICATION_ACTION, uid, action_id & 0xFF)


def resolve_ios_app(bundle_id: str, category_id: int = CATEGORY_OTHER) -> tuple[str, str]:
    """Resolve an iOS AppIdentifier to (display_name, kirigami_icon_name)."""
    clean = str(bundle_id or "").strip()
    if clean in _IOS_BUNDLE_MAP:
        return _IOS_BUNDLE_MAP[clean]
    low = clean.lower()
    for known_id, meta in _IOS_BUNDLE_MAP.items():
        if known_id.lower() == low:
            return meta

    fallback_icon = "preferences-desktop-notification-symbolic"
    if category_id == CATEGORY_INCOMING_CALL:
        fallback_icon = "call-start-symbolic"
    elif category_id == CATEGORY_MISSED_CALL:
        fallback_icon = "call-missed-symbolic"
    elif category_id == CATEGORY_EMAIL:
        fallback_icon = "mail-unread-symbolic"
    elif category_id == CATEGORY_SOCIAL:
        fallback_icon = "dialog-messages-symbolic"
    elif category_id == CATEGORY_SCHEDULE:
        fallback_icon = "view-calendar-symbolic"

    if not clean:
        return ("iPhone", fallback_icon)

    parts = [p for p in clean.split(".") if p]
    if len(parts) >= 2:
        tail = parts[-1]
        if len(parts) > 2 and tail.lower() in ("app", "ios", "mobile", "client"):
            tail = parts[-2]
        pretty = re.sub(r"[-_]+", " ", tail).strip()
        if pretty and pretty[0].islower():
            pretty = pretty[0].upper() + pretty[1:]
        return (pretty or clean, fallback_icon)
    return (clean, fallback_icon)


def extract_otp_code(title: str, message: str) -> str:
    """Extract a contextual 4-8 digit OTP code, avoiding plain numbers/dates/phones."""
    combined = f"{title or ''}\n{message or ''}".strip()
    if not combined or not _OTP_CONTEXT_RE.search(combined):
        return ""

    dash_hit = _OTP_DASH_RE.search(combined)
    if dash_hit:
        return dash_hit.group(1)

    labeled_hit = _OTP_LABELED_RE.search(combined)
    if labeled_hit:
        return labeled_hit.group(1)

    for m in _OTP_NUMBER_RE.finditer(combined):
        candidate = m.group(1)
        start, end = m.span(1)
        prev_ch = combined[start - 1] if start > 0 else ""
        next_ch = combined[end] if end < len(combined) else ""
        # Skip phone prefixes, dates (2026-12-15, 15/12/2026), amounts (100000đ)
        if prev_ch in ("+", "/", "-", ":") or next_ch in ("/", "-", "%", "đ", "d"):
            continue
        if len(candidate) == 4 and (candidate.startswith("19") or candidate.startswith("20")):
            # Likely a calendar year unless keyword appears right next to it
            ctx_window = combined[max(0, start - 20) : min(len(combined), end + 20)]
            if not _OTP_CONTEXT_RE.search(ctx_window):
                continue
        return candidate
    return ""


class AncsDataAssembler:
    """Incrementally reassembles fragmented BLE DataSource chunks for a queued request."""

    def __init__(self) -> None:
        self._buf = bytearray()
        self._expected_uid: int | None = None
        self._expected_attrs: list[int] = []

    def begin_request(self, uid: int, expected_attrs: list[int]) -> None:
        self._buf.clear()
        self._expected_uid = uid
        self._expected_attrs = list(expected_attrs)

    def reset(self) -> None:
        self._buf.clear()
        self._expected_uid = None
        self._expected_attrs = []

    def feed(self, chunk: bytes) -> ParsedAncsAttributes | None:
        if not chunk or self._expected_uid is None:
            return None
        self._buf.extend(chunk)
        return self._try_parse()

    def _try_parse(self) -> ParsedAncsAttributes | None:
        if len(self._buf) < 5:
            return None
        cmd_id, uid = struct.unpack_from("<BI", self._buf, 0)
        if cmd_id != CMD_GET_NOTIFICATION_ATTRIBUTES:
            # Resync past unrelated packets
            self._buf.clear()
            return None

        pos = 5
        values: dict[int, str] = {}
        for attr_id in self._expected_attrs:
            if pos + 3 > len(self._buf):
                return None
            resp_attr, length = struct.unpack_from("<BH", self._buf, pos)
            pos += 3
            if pos + length > len(self._buf):
                return None
            raw_val = bytes(self._buf[pos : pos + length])
            pos += length
            value = raw_val.decode("utf-8", errors="replace").strip("\x00")
            # Told only by the length, before anything is changed: what is cut says so.
            if resp_attr in _TEXT_LIMITS and length >= _TEXT_LIMITS[resp_attr] - 3:
                value = value.rstrip("\ufffd").removesuffix("\u2026") + "\u2026"
            values[resp_attr] = value

        del self._buf[:pos]
        self._expected_uid = None
        self._expected_attrs = []
        return ParsedAncsAttributes(
            uid=uid,
            app_identifier=values.get(ATTR_APP_IDENTIFIER, ""),
            title=values.get(ATTR_TITLE, ""),
            subtitle=values.get(ATTR_SUBTITLE, ""),
            message=values.get(ATTR_MESSAGE, ""),
            date=values.get(ATTR_DATE, ""),
            positive_action_label=values.get(ATTR_POSITIVE_ACTION_LABEL, ""),
            negative_action_label=values.get(ATTR_NEGATIVE_ACTION_LABEL, ""),
        )

