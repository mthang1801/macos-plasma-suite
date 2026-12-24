"""An iPhone sends all its notifications again at each connection and marks only some of them as old."""

from __future__ import annotations

import asyncio
import os
from pathlib import Path
import stat
import tempfile
import unittest

from continuity import ancs_protocol as ancs
from continuity.ancs_client import AncsClient
from continuity.shown_messages import ShownMessages

NEW = ancs.FLAG_NEGATIVE_ACTION


def attributes(uid: int, message: str = "Hello", date: str = "20261225T050213") -> ancs.ParsedAncsAttributes:
    return ancs.ParsedAncsAttributes(uid, "com.apple.MobileSMS", "Someone", "", message, date)


def event(uid: int, flags: int = NEW, category: int = 4) -> ancs.AncsEvent:
    return ancs.AncsEvent(ancs.EVENT_NOTIFICATION_ADDED, flags, category, 1, uid)


class RepeatedMessageTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name) / "state" / "shown.json"

    async def connect(self, *sent: tuple[ancs.AncsEvent, ancs.ParsedAncsAttributes]) -> tuple[list[str], list[bool]]:
        """What a fresh service forwards to the desktop, and what it tells the island is old."""
        texts = {ev.uid: attrs for ev, attrs in sent}
        desktop: list[str] = []
        old: list[bool] = []

        async def record(ev: ancs.AncsEvent, attrs: ancs.ParsedAncsAttributes) -> None:
            old.append(ev.is_pre_existing)

        async def forward(ev: ancs.AncsEvent, attrs: ancs.ParsedAncsAttributes) -> None:
            desktop.append(attrs.message)

        async def write(payload: bytes) -> bool:
            client._attr_future.set_result(texts[int.from_bytes(payload[1:5], "little")])
            return True

        client = AncsClient(device_name="test", on_notification=record, shown=ShownMessages(self.path))
        client._write_control_point = write
        client._forward_desktop_notification = forward
        for ev, _ in sent:
            client._queue.put_nowait(ev)
        worker = asyncio.create_task(client._attr_worker())
        async with asyncio.timeout(5):
            while len(old) < len(sent):
                await asyncio.sleep(0)
        for _ in range(5):
            await asyncio.sleep(0)
        worker.cancel()
        await asyncio.gather(worker, return_exceptions=True)
        return desktop, old

    async def test_a_message_is_shown_once_over_connections_and_restarts(self) -> None:
        self.assertEqual(await self.connect((event(1), attributes(1))), (["Hello"], [False]))
        # The phone numbers its messages anew when it likes.
        self.assertEqual(await self.connect((event(7), attributes(7))), ([], [True]))

    async def test_a_message_that_came_while_away_is_shown(self) -> None:
        await self.connect((event(1), attributes(1)))
        desktop, _ = await self.connect((event(1), attributes(1)), (event(2), attributes(2, "Missed")))
        self.assertEqual(desktop, ["Missed"])

    async def test_the_same_words_sent_again_are_a_new_message(self) -> None:
        first, again = attributes(1, date="20261225T050213"), attributes(2, date="20261225T050214")
        self.assertEqual((await self.connect((event(1), first), (event(2), again)))[0], ["Hello", "Hello"])

    async def test_a_call_is_never_taken_for_an_old_one(self) -> None:
        call = event(1, category=ancs.CATEGORY_INCOMING_CALL)
        await self.connect((call, attributes(1)))
        self.assertEqual((await self.connect((call, attributes(1))))[0], ["Hello"])

    async def test_what_the_phone_marks_as_old_stays_quiet(self) -> None:
        desktop, old = await self.connect((event(1, NEW | ancs.FLAG_PRE_EXISTING), attributes(1)))
        self.assertEqual((desktop, old), ([], [True]))


class ShownMessagesTests(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name) / "state" / "shown.json"

    def test_the_file_holds_no_text_and_is_private(self) -> None:
        shown = ShownMessages(self.path)
        shown.add(attributes(1, "Code 123456"))
        shown.save()
        self.assertNotIn("123456", self.path.read_text())
        self.assertNotIn("Someone", self.path.read_text())
        self.assertEqual(stat.S_IMODE(os.stat(self.path).st_mode), 0o600)

    def test_it_forgets_the_oldest_but_not_what_the_phone_still_has(self) -> None:
        shown = ShownMessages(self.path, limit=3)
        for uid in (1, 2, 3):
            self.assertTrue(shown.add(attributes(uid, str(uid))))
        self.assertFalse(shown.add(attributes(1, "1")))
        self.assertTrue(shown.add(attributes(4, "4")))
        shown.save()
        again = ShownMessages(self.path, limit=3)
        self.assertEqual([again.add(attributes(9, text)) for text in ("1", "3", "4")], [False] * 3)
        self.assertTrue(again.add(attributes(9, "2")))

    def test_a_broken_file_or_folder_stops_nothing(self) -> None:
        self.path.parent.mkdir()
        for content in ("{", "[1, null]", '{"a": 1}', "\ud800".encode("utf-8", "surrogatepass")):
            self.path.write_bytes(content if isinstance(content, bytes) else content.encode())
            self.assertTrue(ShownMessages(self.path).add(attributes(1)))
        shown = ShownMessages(self.path / "no folder" / "shown.json")
        shown.add(attributes(1))
        shown.save()

    def test_nothing_new_writes_nothing(self) -> None:
        shown = ShownMessages(self.path)
        shown.save()
        self.assertFalse(self.path.exists())


if __name__ == "__main__":
    unittest.main()
