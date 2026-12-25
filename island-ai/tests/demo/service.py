#!/usr/bin/env python3
"""The scripted stand-in for the Island AI service, for recording the demo.

It answers the requests of the real tab (com.macosglass.IslandAI1 /Chat Dispatch)
from the invented data of content.py: no account, no CLI, no network. What it
says follows internal/broker/{broker,history,compose,panel,markdown}.go, and it
refuses what they refuse for the requests the scenes make, so that a clip cannot
show something the real service would not do. Not modelled: a draft staying with
its conversation, byte limits, secret warnings, delete-all and sign-out.

DEMO_STATE   "new" (empty conversation), "talk"/"short"/"long" (a stored one is open)
DEMO_CONSENT "no" asks before the first files are sent
"""
import datetime
import html
import json
import math
import os
import time
import unicodedata

import dbus
import dbus.mainloop.glib
import dbus.service
from gi.repository import GLib

import content

IFACE = "com.macosglass.IslandAI1"
OPENING = 0.4      # s until the worker has the message
THINKING = 0.6     # s until the first word
SPEED = 110        # characters of an answer in a second
PIECE = 12         # characters come in pieces
EXPORT_STEP = 0.5  # s for one conversation of a download
# The worker of a trial lives 40 minutes and takes 5 turns
# (tests/agyvm/interactive.go). A conversation it has not seen can be read, not continued.
WORKER_LIFE = datetime.timedelta(minutes=40)
TURN_LIMIT = 5
MAX_ITEMS = 5


def chat_id(n):
    return "%032x" % n


def render_inline(text):
    out, i = [], 0
    while i < len(text):
        if text.startswith("**", i) and text.find("**", i + 2) > 0:
            end = text.find("**", i + 2)
            out.append("<b>%s</b>" % render_inline(text[i + 2:end]))
            i = end + 2
        elif text[i] == "`" and text.find("`", i + 1) > 0:
            end = text.find("`", i + 1)
            out.append('<font face="monospace">%s</font>' % html.escape(text[i + 1:end]))
            i = end + 1
        else:
            out.append(html.escape(text[i]))
            i += 1
    return "".join(out)


def fold(text):
    """Case and accents are ignored by the search (internal/text/fold.go)."""
    plain = unicodedata.normalize("NFD", text.lower().replace("đ", "d"))
    return "".join(c for c in plain if not unicodedata.combining(c))


def markdown_blocks(text):
    """Headings, list items, fenced code and paragraphs, as the broker splits them."""
    blocks, lines, i = [], text.split("\n"), 0
    while i < len(lines):
        line = lines[i]
        if not line.strip():
            i += 1
        elif line.startswith("```"):
            end = lines.index("```", i + 1) if "```" in lines[i + 1:] else len(lines)
            blocks.append(("code", "\n".join(lines[i + 1:end]), line[3:]))
            i = end + 1
        elif line.startswith("## "):
            blocks.append(("heading", render_inline(line[3:]), ""))
            i += 1
        elif line.startswith("- "):
            blocks.append(("list", render_inline(line[2:]), ""))
            i += 1
        else:
            para = [render_inline(line)]
            i += 1
            while i < len(lines) and lines[i].strip() and not lines[i].startswith(("- ", "## ", "```")):
                para.append(render_inline(lines[i]))
                i += 1
            blocks.append(("text", "<br>".join(para), ""))
    return blocks


class Service:
    def __init__(self, state, consent):
        now = datetime.datetime.now()
        self.chats, self.order = {}, []
        for n, (title, model, ago, pinned) in enumerate(content.ROWS):
            at = now - datetime.timedelta(minutes=ago)
            question, names, reply = content.TALKS.get(title, (title, [], "Được, mình giúp bạn ngay."))
            self.add_chat(chat_id(n + 1), title, model, at, pinned, [
                self.question(question, names),
                self.stored(reply, at, 6000)])
        self.next_chat = 100
        self.current, self.view, self.rev = "", 1, 1
        self.run = chat_id(0xbeef)
        self.phase, self.used = "ready", 0
        self.model, self.effort, self.catalog_dirty, self.model_until = "hydrogen", "Medium", False, 0
        self.items, self.item_no = [], 0
        self.consent = consent
        self.turn, self.live = None, None
        self.recording, self.clips, self.playing, self.play_until = None, 0, "", 0
        self.export = None
        self.rating = {}
        self.downloads = os.path.expanduser("~/Downloads")
        if state != "new":  # a conversation is open already
            title, question, names, reply = content.SHORT_TALK if state == "short" else content.STORE_TALK
            at = now - datetime.timedelta(minutes=2)
            messages = [self.question(question, names), self.stored(reply, at, 9000)]
            if state == "long":
                question, reply = content.FOLLOW_UP
                messages += [self.question(question, []), self.stored(reply, at, 5000)]
            self.add_chat(chat_id(99), title, "Hydrogen", at, False, messages)
            self.current = chat_id(99)
        # The turns this worker has taken already.
        self.used = sum(m["role"] == "user" for cid, c in self.chats.items() if self.access(cid) == "open"
                        for m in c["messages"])

    # ---- what the broker allows ----
    def access(self, cid):
        return "open" if datetime.datetime.now() - self.chats[cid]["at"] < WORKER_LIFE else "ended"

    def composing(self):
        """Files can be added and taken (composeAllowedState, compose.go)."""
        return self.phase in ("ready", "streaming", "interrupted") and not self.recording

    def can_send(self):
        return (self.phase == "ready" and self.used < TURN_LIMIT and not self.recording
                and not (self.turn and self.turn["State"] == "opening")
                and (not self.current or self.access(self.current) == "open"))

    def require(self, allowed, name="InvalidAction"):
        if not allowed:
            print("REFUSED", name, flush=True)
            self.refuse(name)

    # ---- conversations ----
    def add_chat(self, cid, title, model, at, pinned, messages):
        self.chats[cid] = dict(title=title, model=model, at=at, pinned=pinned, archived=False, messages=messages)

    def question(self, text, names):
        return dict(role="user", text=text + "".join("\n📎 " + n for n in names))

    def stored(self, text, at, millis, status="done"):
        return dict(role="assistant", text=text, ended=int(at.timestamp() * 1000), millis=millis, status=status)

    def panel(self):
        """The rows of the viewed conversation."""
        blocks = []
        if not self.current:
            return blocks
        for no, m in enumerate(self.chats[self.current]["messages"], 1):
            row = dict(ID=no, Conversation=1, Language="")
            if m["role"] == "user":
                blocks.append(dict(row, Role="user", Kind="text", Text=m["text"], Message=no))
                continue
            for kind, text, lang in markdown_blocks(m["text"]):
                blocks.append(dict(row, Role="assistant", Kind=kind, Text=text, Language=lang, Message=no))
            blocks[-1].update(Ended=m["ended"], Millis=m["millis"], Status=m["status"],
                              Rating=self.rating.get((self.current, no), ""))
            if m["status"] == "stopped":
                blocks.append(dict(row, ID=no + 1000, Role="notice", Kind="text", Text="[Đã dừng.]"))
        return blocks

    # ---- time ----
    def streamed(self):
        lt = self.live
        n = int(max(0, time.time() - lt["start"] - THINKING) * SPEED)
        return lt["answer"][:n - n % PIECE if n < len(lt["answer"]) else n]

    def finish(self, status):
        lt, self.live = self.live, None
        text = self.streamed_text if status == "stopped" else lt["answer"]
        millis = int((time.time() - lt["start"]) * 1000)
        self.chats[lt["chat"]]["messages"].append(self.stored(text, datetime.datetime.now(), millis, status))
        self.phase, self.rev = "ready", self.rev + 1

    def tick(self):
        now = time.time()
        if self.turn and self.turn["State"] == "opening" and now - self.turn_at >= OPENING:
            p = self.pending
            if not p["chat"]:
                self.next_chat += 1
                p["chat"] = chat_id(self.next_chat)
                title = p["text"].split("\n")[0].strip() or p["names"][0]
                self.add_chat(p["chat"], title, self.model.title(), datetime.datetime.now(), False, [])
                self.current = p["chat"]
            chat = self.chats[p["chat"]]
            chat["messages"].append(self.question(p["text"], p["names"]))
            chat["at"], chat["model"] = datetime.datetime.now(), self.model.title()
            self.items = []
            self.turn = dict(Token=self.turn["Token"], State="sent")
            self.live = dict(chat=p["chat"], start=now, answer=content.answer_for(p["text"]))
            self.phase, self.used, self.rev = "streaming", self.used + 1, self.rev + 1
        if self.live and self.streamed() == self.live["answer"]:
            self.finish("done")
        if self.model_until and now >= self.model_until:
            self.model_until, self.phase, self.catalog_dirty = 0, "ready", True
        if self.playing and now >= self.play_until:
            self.playing = ""

    # ---- replies ----
    def base(self):
        self.tick()
        v = dict(State=self.phase, Model="gemini-4-" + self.model, Used=self.used, Items=self.items,
                 ShareAccepted=self.consent, Audio=True, CanRecord=True,
                 View=self.view, Rev=self.rev, Run=self.run)
        if self.current:
            v.update(Chat=self.current, Title=self.chats[self.current]["title"], Access=self.access(self.current))
        # The broker names the conversation of a turn from the moment it takes it.
        if self.live:
            v["Live"] = self.live["chat"]
        elif self.turn and self.turn["State"] == "opening" and self.pending["chat"]:
            v["Live"] = self.pending["chat"]
        if self.turn:
            v["Turn"] = self.turn
        if self.recording:
            t = time.time() - self.recording
            level = 0.45 + 0.3 * math.sin(t * 9) * math.sin(t * 2.3) + 0.12 * math.sin(t * 23)
            v["Recording"] = dict(Seconds=round(t, 2), Level=round(max(0.05, min(1, level)), 3))
        if self.playing:
            v["Playing"] = self.playing
        return v

    def catalog(self):
        return dict(
            Models=[dict(Value="gemini-4-" + m, Name="Gemini 4 " + m.title(), Current=m == self.model)
                    for m in ("neon", "carbon", "hydrogen")],
            Efforts=[dict(Value=e.lower(), Name=e, Current=e == self.effort) for e in ("Low", "Medium", "High")])

    def export_view(self):
        x = self.export
        if not x:
            return None
        done = min(x["total"], int((time.time() - x["start"]) / EXPORT_STEP))
        state = "done" if done == x["total"] else "running"
        if state == "done" and not os.path.exists(x["path"]):
            os.makedirs(os.path.dirname(x["path"]), exist_ok=True)
            open(x["path"], "wb").write(b"PK\x05\x06" + bytes(18))
        return dict(State=state, Done=done, Total=x["total"], Name=os.path.basename(x["path"]),
                    Folder=os.path.dirname(x["path"]))

    def poll(self, cursor):
        v = self.base()
        parts = [int(p) for p in cursor.split(":")]
        view, n, k = parts if len(parts) == 3 else [-1] + parts
        if view >= 0 and view != self.view:
            n, k = 0, 0
        blocks = self.panel()
        preview = self.streamed().encode() if self.live and self.live["chat"] == self.current else b""
        if n < len(blocks):
            k = 0
        if n == 0 and k == 0 or self.catalog_dirty:
            v.update(self.catalog())
            self.catalog_dirty = False
        v.update(Blocks=blocks[n:], Delta=preview[k:].decode(), More=False,
                 Next="%d:%d" % (len(blocks), len(preview)))
        x = self.export_view()
        if x:
            v["Export"] = x
        return v

    def history(self, q):
        now = datetime.datetime.now()
        rows = [(cid, c) for cid, c in self.chats.items()
                if c["archived"] == q["Archived"] and fold(q["Search"].strip()) in fold(c["title"])]
        rows.sort(key=lambda r: (not r[1]["pinned"], -r[1]["at"].timestamp()))
        out = []
        for cid, c in rows:
            days = (now.date() - c["at"].date()).days
            group = ("today" if days <= 0 else "yesterday" if days == 1 else "week" if days <= 7
                     else "month" if days <= 30 else c["at"].strftime("%Y-%m"))
            live = self.live and self.live["chat"] == cid
            out.append(dict(ID=cid, Title=c["title"], Model=c["model"], Time=c["at"].strftime("%H:%M"),
                            Group="pinned" if c["pinned"] else group, Pinned=c["pinned"],
                            State="live" if live else "current" if cid == self.current else ""))
        v = dict(Rows=out, Next="", Archived=sum(c["archived"] for c in self.chats.values()),
                 Total=sum(not c["archived"] for c in self.chats.values()), Rev=self.rev, Run=self.run)
        x = self.export_view()
        if x:
            v["Export"] = x
        return v

    def add_item(self, name, kind, size, thumb="", seconds=0):
        self.require(len(self.items) < MAX_ITEMS)  # the broker rejects a sixth file
        self.item_no += 1
        item = dict(ID="item%d" % self.item_no, Kind=kind, Name=name, Warn="", Thumb=thumb, Bytes=size)
        if seconds:
            item["Seconds"] = seconds
        self.items = self.items + [item]

    def refuse(self, name):
        raise dbus.DBusException("", name=IFACE + ".Error." + name)

    def dispatch(self, req):
        verb, _, arg = req.partition(":")
        if verb == "poll":
            return self.poll(arg)
        self.tick()
        if verb == "history":
            return self.history(json.loads(arg))
        if verb == "turn":
            q = json.loads(arg)
            self.require(self.can_send() and q.get("Chat", "") == self.current
                         and (q["Text"].strip() or self.items), "InvalidTurn")
            self.require(q.get("Items", []) == [i["ID"] for i in self.items], "ItemsChanged")
            self.require(self.consent or not self.items, "ConsentRequired")
            self.pending = dict(chat=self.current, text=q["Text"], names=[i["Name"] for i in self.items])
            self.turn, self.turn_at = dict(Token=q["Token"], State="opening"), time.time()
            self.phase = "connecting"
        elif verb == "cancel" and self.live:
            self.streamed_text = self.streamed()
            self.finish("stopped")
        elif verb == "share-accept":
            self.require(self.phase in ("ready", "streaming", "interrupted"))
            self.consent = True
        elif verb in ("find", "mention", "attach", "paste") and not self.composing():
            self.require(False)
        elif verb == "find":
            return dict(self.base(), Folders=self.folders(), Partial=False, Matches=[
                dict(Folder="f1", Rel=n, Name=n) for n in content.FOLDER_FILES if arg.lower() in n])
        elif verb == "folders":
            return dict(self.base(), Folders=self.folders())
        elif verb == "mention":
            name = json.loads(arg)["Rel"]
            self.add_item(name, *content.FOLDER_FILES[name])
            return dict(self.base(), Rejected=[])
        elif verb == "attach":
            for url in json.loads(arg):
                path = GLib.filename_from_uri(url)[0]
                name = os.path.basename(path)
                image = name.endswith((".png", ".jpg"))
                self.add_item(name, "image" if image else "pdf" if name.endswith(".pdf") else "text",
                              os.path.getsize(path), url if image else "")
            return dict(self.base(), Rejected=[])
        elif verb == "paste":
            path = os.path.join(os.environ["BENCH_DIR"], "clipboard.png")
            with open(path, "wb") as f:
                import subprocess
                subprocess.run(["wl-paste", "-t", "image/png"], stdout=f, timeout=2, check=True)
            self.add_item("clipboard.png", "image", os.path.getsize(path), "file://" + path)
            return dict(self.base(), Rejected=[])
        elif verb == "detach":
            self.require(self.phase in ("ready", "streaming", "interrupted", "choose"))
            self.items = [i for i in self.items if i["ID"] != arg]
            self.playing = "" if self.playing == arg else self.playing
        elif verb in ("model", "effort"):
            self.require(self.phase == "ready" and not self.recording)
            if verb == "model":
                if arg == "default":  # the default is Hydrogen with medium effort
                    self.model, self.effort = "hydrogen", "Medium"
                else:
                    self.model = arg.rsplit("-", 1)[1]
            else:
                self.effort = arg.title()
            self.phase, self.model_until = "connecting", time.time() + 0.5
            self.catalog_dirty = True
            return dict(self.base(), **self.catalog())
        elif verb == "rec-start":
            self.require(self.phase == "ready" and not self.recording and len(self.items) < MAX_ITEMS)
            self.recording, self.playing = time.time(), ""
        elif verb in ("rec-stop", "rec-cancel") and self.recording:
            seconds, self.recording = time.time() - self.recording, None
            if verb == "rec-stop":
                self.clips += 1
                self.add_item("Ghi âm %d.wav" % self.clips, "audio", int(32000 * seconds), seconds=round(seconds, 2))
        elif verb == "rec-play":
            item = next((i for i in self.items if i["ID"] == arg and i["Kind"] == "audio"), None)
            self.require(item and not self.recording)
            self.playing, self.play_until = arg, time.time() + item["Seconds"]
        elif verb == "rec-play-stop":
            self.playing = ""
        elif verb == "chat-open":
            self.require(arg in self.chats)
            self.current, self.turn = arg, None
            self.view += 1
        elif verb in ("chat-new", "chat-carry"):
            self.current, self.turn = "", None
            self.view += 1
        elif verb.startswith("chat-"):
            self.change(verb, json.loads(arg))
        elif verb == "export":
            q = json.loads(arg)
            self.require(not self.export or self.export_view()["State"] != "running", "ChatBusy")
            total = len(q["IDs"]) if "IDs" in q else sum(not c["archived"] for c in self.chats.values())
            self.export = dict(path=q["Path"], total=total, start=time.time())
            return dict(self.base(), Export=self.export_view())
        elif verb in ("export-close", "export-cancel"):
            self.export = None
        elif verb == "rate":
            q = json.loads(arg)
            self.rating[(q["Chat"], q["Message"])] = q["Value"]
        return self.base()

    def folders(self):
        return [dict(ID="f1", Name="Tài liệu", Parent="")]

    def change(self, verb, q):
        ids = q.get("IDs") or [q.get("ID")]
        if verb == "chat-rename":
            self.require(1 <= len(q["Title"].strip()) <= 80)
        if verb in ("chat-archive", "chat-delete"):
            self.require(not (self.live and self.live["chat"] in ids), "ChatBusy")
        for cid in ids:
            if cid not in self.chats:
                continue
            if verb == "chat-rename":
                self.chats[cid]["title"] = q["Title"]
            elif verb == "chat-pin":
                self.chats[cid]["pinned"] = q["On"]
            elif verb == "chat-archive":
                self.chats[cid]["archived"] = q["On"]
            elif verb == "chat-delete":
                del self.chats[cid]
        self.rev += 1


class Bus(dbus.service.Object):
    def __init__(self, bus, service):
        self.service = service
        super().__init__(bus, "/Chat")

    @dbus.service.method(IFACE, in_signature="s", out_signature="s")
    def Dispatch(self, request):
        request = str(request)
        if not request.startswith("poll:"):
            print("REQ", request, flush=True)
        return json.dumps(self.service.dispatch(request), ensure_ascii=False)


def main():
    dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
    bus = dbus.SessionBus()
    name = dbus.service.BusName(IFACE, bus)
    Bus(bus, Service(os.environ.get("DEMO_STATE", "new"), os.environ.get("DEMO_CONSENT") != "no"))
    print("service ready", name.get_name(), flush=True)
    GLib.MainLoop().run()


if __name__ == "__main__":
    main()
