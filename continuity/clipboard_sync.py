"""Two-way KDE Wayland / Klipper clipboard synchronization with echo deduplication."""

from __future__ import annotations

import asyncio
from dataclasses import dataclass, asdict
import hashlib
import shutil
import time


@dataclass
class ClipboardEntry:
    id: int
    text: str
    preview: str
    direction: str  # "from_iphone" | "to_iphone"
    source: str
    timestamp: float
    is_url: bool

    def to_dict(self) -> dict:
        data = asdict(self)
        data["isUrl"] = data.pop("is_url")
        return data


def _sha256(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8", errors="replace")).hexdigest()


def _make_preview(text: str, max_len: int = 84) -> str:
    single = " ".join(text.split())
    if len(single) <= max_len:
        return single
    return single[: max_len - 1] + "…"


def _is_web_url(text: str) -> bool:
    s = text.strip().lower()
    return s.startswith("http://") or s.startswith("https://")


class ClipboardSync:
    """Reads/writes KDE Plasma clipboard safely and stores recent sync history."""

    MAX_TEXT_BYTES = 256 * 1024

    def __init__(self, *, mock_mode: bool = False, max_history: int = 5) -> None:
        self.mock_mode = mock_mode
        self.max_history = max_history
        self._seq = 0
        self._history: list[ClipboardEntry] = []
        self._last_hash = ""
        self._last_hash_time = 0.0
        self._mock_clipboard = ""
        self._qdbus_bin = shutil.which("qdbus-qt6") or shutil.which("qdbus6") or shutil.which("qdbus")
        self._wl_copy = shutil.which("wl-copy")
        self._wl_paste = shutil.which("wl-paste")

    def history_dicts(self) -> list[dict]:
        return [e.to_dict() for e in self._history]

    def latest_dict(self) -> dict | None:
        return self._history[0].to_dict() if self._history else None

    async def read_kde_clipboard(self) -> str:
        if self.mock_mode:
            return self._mock_clipboard

        if self._qdbus_bin:
            out = await self._run_stdout(
                [self._qdbus_bin, "org.kde.klipper", "/klipper", "org.kde.klipper.klipper.getClipboardContents"],
                timeout=1.5,
            )
            if out is not None:
                return out

        if self._wl_paste:
            out = await self._run_stdout([self._wl_paste, "--no-newline"], timeout=1.5)
            if out is not None:
                return out

        return self._mock_clipboard

    async def write_kde_clipboard(self, text: str) -> bool:
        if self.mock_mode:
            self._mock_clipboard = text
            return True

        wrote = False
        if self._qdbus_bin:
            rc = await self._run_rc(
                [self._qdbus_bin, "org.kde.klipper", "/klipper", "org.kde.klipper.klipper.setClipboardContents", text],
                timeout=1.5,
            )
            wrote = rc == 0

        if self._wl_copy:
            rc = await self._run_rc([self._wl_copy], input_text=text, timeout=1.5)
            wrote = wrote or (rc == 0)

        return wrote

    def _record_entry(self, text: str, direction: str, source: str) -> ClipboardEntry:
        self._seq += 1
        entry = ClipboardEntry(
            id=self._seq,
            text=text,
            preview=_make_preview(text),
            direction=direction,
            source=source,
            timestamp=time.time(),
            is_url=_is_web_url(text),
        )
        # Avoid consecutive duplicate entries with same direction & hash
        h = _sha256(text)
        if self._history and _sha256(self._history[0].text) == h and self._history[0].direction == direction:
            self._history[0] = entry
        else:
            self._history.insert(0, entry)
            del self._history[self.max_history :]
        self._last_hash = h
        self._last_hash_time = entry.timestamp
        return entry

    async def receive_from_iphone(self, text: str, source: str = "iPhone") -> tuple[ClipboardEntry, bool]:
        """Store text sent by iPhone into KDE clipboard; returns (entry, is_duplicate)."""
        clean = str(text)
        if len(clean.encode("utf-8", errors="replace")) > self.MAX_TEXT_BYTES:
            raise ValueError("Clipboard payload exceeds 256 KB limit")
        if not clean:
            raise ValueError("Clipboard payload is empty")

        now = time.time()
        h = _sha256(clean)
        is_dup = (h == self._last_hash) and ((now - self._last_hash_time) < 2.0)
        await self.write_kde_clipboard(clean)
        entry = self._record_entry(clean, "from_iphone", source or "iPhone")
        return entry, is_dup

    async def stage_from_kde(self, explicit_text: str | None = None) -> ClipboardEntry:
        """Read current KDE clipboard (or explicit text) and record it as latest outgoing item."""
        text = explicit_text if explicit_text is not None else await self.read_kde_clipboard()
        if not text:
            raise ValueError("KDE clipboard is empty")
        if len(text.encode("utf-8", errors="replace")) > self.MAX_TEXT_BYTES:
            raise ValueError("Clipboard payload exceeds 256 KB limit")
        if self.mock_mode and explicit_text is not None:
            self._mock_clipboard = explicit_text
        return self._record_entry(text, "to_iphone", "KDE")

    async def pull_for_iphone(self) -> tuple[str, ClipboardEntry | None]:
        """Return live KDE clipboard text for iPhone shortcut download."""
        text = await self.read_kde_clipboard()
        if text:
            entry = self._record_entry(text, "to_iphone", "KDE")
            return text, entry
        if self._history:
            return self._history[0].text, self._history[0]
        return "", None

    @staticmethod
    async def _run_stdout(cmd: list[str], timeout: float) -> str | None:
        try:
            proc = await asyncio.create_subprocess_exec(
                *cmd,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.DEVNULL,
            )
            stdout, _ = await asyncio.wait_for(proc.communicate(), timeout=timeout)
            if proc.returncode != 0:
                return None
            val = stdout.decode("utf-8", errors="replace")
            # qdbus appends a trailing newline on strings
            if val.endswith("\n") and "qdbus" in cmd[0]:
                val = val[:-1]
            return val
        except Exception:
            return None

    @staticmethod
    async def _run_rc(cmd: list[str], *, input_text: str | None = None, timeout: float = 1.5) -> int:
        try:
            proc = await asyncio.create_subprocess_exec(
                *cmd,
                stdin=asyncio.subprocess.PIPE if input_text is not None else asyncio.subprocess.DEVNULL,
                stdout=asyncio.subprocess.DEVNULL,
                stderr=asyncio.subprocess.DEVNULL,
            )
            data = input_text.encode("utf-8") if input_text is not None else None
            await asyncio.wait_for(proc.communicate(input=data), timeout=timeout)
            return proc.returncode or 0
        except Exception:
            return 1

