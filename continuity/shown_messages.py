"""Remembers which iPhone messages the desktop has shown, also over a restart.

An iPhone sends every notification it holds again at each connection, and marks only some of them as
"pre-existing". Without a memory the rest would come up as new each time.
"""

from __future__ import annotations

import hashlib
import json
import logging
import os
from pathlib import Path

from .ancs_protocol import ParsedAncsAttributes

LOG = logging.getLogger("continuity.shown")


class ShownMessages:
    """Digests only, never the text. Without a path it forgets everything at the end of the service."""

    def __init__(self, path: Path | None = None, limit: int = 500) -> None:
        self._path = path
        self._limit = limit
        self._digests: dict[str, None] = {}  # the least recently met first
        self._changed = False
        if path is None:
            return
        try:
            stored = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(stored, list):
                self._digests = dict.fromkeys([d for d in stored if isinstance(d, str)][-limit:])
        except FileNotFoundError:
            pass
        except (OSError, ValueError) as exc:
            LOG.warning("Cannot read %s: %s", path, type(exc).__name__)

    def add(self, attrs: ParsedAncsAttributes) -> bool:
        """Whether this message is new. The phone's number for it is left out: it can change."""
        # The date is to the second, so the same words sent again count as new.
        fields = (attrs.app_identifier, attrs.title, attrs.subtitle, attrs.message, attrs.date)
        digest = hashlib.sha256(json.dumps(fields).encode()).hexdigest()[:32]
        new = digest not in self._digests
        self._digests.pop(digest, None)
        self._digests[digest] = None
        if len(self._digests) > self._limit:
            del self._digests[next(iter(self._digests))]
        self._changed = True
        return new

    def save(self) -> None:
        if self._path is None or not self._changed:
            return
        self._changed = False
        tmp = self._path.with_suffix(".tmp")
        try:
            self._path.parent.mkdir(parents=True, exist_ok=True)
            with open(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w", encoding="utf-8") as out:
                json.dump(list(self._digests), out)
            os.replace(tmp, self._path)
        except OSError as exc:
            LOG.warning("Cannot write %s: %s", self._path, type(exc).__name__)
