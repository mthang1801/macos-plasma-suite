"""The AI key, prompts and screen text must never reach a command line or a DataSource name.

Run: python3 -m unittest discover -s tests/visualintelligence
The widget test needs qmltestrunner (PATH or $QMLTESTRUNNER) and is skipped without it.
"""

from __future__ import annotations

import contextlib
import http.server
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import textwrap
import threading
import time
import unittest
from unittest.mock import patch
import urllib.parse

from PIL import Image

REPO_ROOT = Path(__file__).resolve().parents[2]
CODE_DIR = REPO_ROOT / "plasmoids" / "visualintelligence" / "contents" / "code"
ENGINE = CODE_DIR / "vi_engine.py"
sys.path.insert(0, str(CODE_DIR))

import vi_engine  # noqa: E402

KEY = "DUMMY-KEY-1f2e3d"
PROMPT = "DUMMY-PROMPT it's \"quoted\"; $(false) %41 \\ é 🙂\nsecond line"
OCR = "DUMMY-OCR = a, b\n[General]\nrequest=x"
MARKERS = ("DUMMY",)
QMLTESTRUNNER = os.environ.get("QMLTESTRUNNER") or shutil.which("qmltestrunner") or shutil.which("qmltestrunner-qt6")

RECORDER = """\
#!{python}
import json, os, sys
stdin = "" if sys.stdin is None or sys.stdin.isatty() else sys.stdin.buffer.read().decode("utf-8", "replace")
with open({log!r}, "a", encoding="utf-8") as log:
    log.write(json.dumps({{"argv": sys.argv, "stdin": stdin}}) + "\\n")
if not sys.argv[0].endswith("wl-copy"):  # the real one prints nothing
    print("tool answer")
"""

# Logs the engine's own command line and the one of the process that started it.
PYTHON_WRAPPER = """\
#!/bin/sh
{{ tr '\\0' ' ' < /proc/$$/cmdline; echo; tr '\\0' ' ' < /proc/$PPID/cmdline; echo; }} >> '{log}'
exec '{python}' "$@"
"""


class Workspace(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory(prefix="vi-secret-test-")
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.run_dir = self.root / "run"
        self.run_dir.mkdir(mode=0o700)
        self.tool_log = self.root / "tools.jsonl"
        self.env = {
            "PATH": str(self.bin),
            "HOME": str(self.root),
            "XDG_RUNTIME_DIR": str(self.run_dir),
            "XDG_PICTURES_DIR": str(self.root / "pictures"),
            "LANG": "C.UTF-8",
        }

    def add_script(self, name: str, content: str) -> None:
        script = self.bin / name
        script.write_text(content, encoding="utf-8")
        script.chmod(0o755)

    def add_recorder(self, name: str) -> None:
        self.add_script(name, RECORDER.format(python=sys.executable, log=str(self.tool_log)))

    def tool_calls(self) -> list[dict]:
        if not self.tool_log.is_file():
            return []
        return [json.loads(line) for line in self.tool_log.read_text(encoding="utf-8").splitlines()]

    def store_request(self, **fields: str) -> Path:
        """Same file layout as QtCore Settings writes for the widget."""
        path = self.run_dir / "macos-visual-intelligence" / "request-test.ini"
        path.parent.mkdir(exist_ok=True)
        path.write_text(f"[General]\nrequest={urllib.parse.quote(json.dumps(fields))}\n", encoding="ascii")
        return path

    def run_engine(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, "-B", str(ENGINE), *args],
            env=self.env, capture_output=True, text=True, timeout=20, check=False,
        )

    def assert_no_marker(self, text: str) -> None:
        for marker in MARKERS:
            self.assertNotIn(marker, text)


class EngineRequestTests(Workspace):
    def test_cli_providers_get_the_prompt_on_stdin(self) -> None:
        for provider, tool in (("cli_claude", "claude"), ("cli_gemini", "gemini")):
            with self.subTest(provider):
                self.tool_log.unlink(missing_ok=True)
                self.add_recorder(tool)
                request = self.store_request(prompt=PROMPT, ocrText=OCR, provider=provider, apiKey=KEY)
                out = json.loads(self.run_engine("ask", "--request-file", str(request)).stdout or "null")
                self.assertEqual(out, {"ok": True, "action": "ask", "provider": tool, "answer": "tool answer"})
                (call,) = self.tool_calls()
                self.assert_no_marker(" ".join(call["argv"]))
                self.assertIn(PROMPT, call["stdin"])
                self.assertIn(OCR, call["stdin"])

    def test_copy_text_reaches_the_clipboard_tool_on_stdin(self) -> None:
        self.add_recorder("wl-copy")
        request = self.store_request(text=OCR)
        out = json.loads(self.run_engine("copy-text", "--request-file", str(request)).stdout or "null")
        self.assertEqual(out["ok"], True)
        (call,) = self.tool_calls()
        self.assert_no_marker(" ".join(call["argv"]))
        self.assertEqual(call["stdin"], OCR)

    def test_copy_text_with_a_broken_surrogate_still_copies(self) -> None:
        self.add_recorder("wl-copy")
        request = self.store_request(text="cut \ud83d here")
        self.run_engine("copy-text", "--request-file", str(request))
        self.assertEqual([call["stdin"] for call in self.tool_calls()], ["cut \ufffd here"])

    def test_request_file_is_deleted_after_reading(self) -> None:
        self.env["MACOS_GLASS_SANDBOX"] = "1"
        request = self.store_request(prompt=PROMPT, ocrText=OCR, apiKey=KEY)
        out = json.loads(self.run_engine("ask", "--request-file", str(request)).stdout or "null")
        self.assertIn(PROMPT, out["answer"])
        self.assertFalse(request.exists())

    def test_missing_or_damaged_request_reports_an_error(self) -> None:
        damaged = self.store_request(prompt=PROMPT)
        damaged.write_text("[General]\nrequest=%7B%22prompt\n", encoding="ascii")
        for action in ("ask", "copy-text"):
            for path in (str(self.run_dir / "gone.ini"), "", str(damaged)):
                with self.subTest(action=action, path=path):
                    out = json.loads(self.run_engine(action, "--request-file", path).stdout or "null")
                    self.assertIsNotNone(out)
                    self.assertEqual((out["ok"], out["action"]), (False, action))

    def test_command_line_rejects_secret_options(self) -> None:
        for args in (("ask", "--api-key", KEY), ("ask", "--prompt", PROMPT),
                     ("ask", "--ocr-text", OCR), ("copy-text", "--text", OCR)):
            with self.subTest(args[1]):
                self.assertEqual(self.run_engine(*args).returncode, 2)

    def test_unread_requests_are_pruned(self) -> None:
        old = self.store_request(apiKey=KEY)
        os.utime(old, (time.time() - 3600,) * 2)
        fresh = old.with_name("request-fresh.ini")
        fresh.write_text("[General]\n", encoding="ascii")
        vi_engine.prune_temp_files(old.parent)
        self.assertFalse(old.exists())
        self.assertTrue(fresh.exists())


class ProviderKeyTests(Workspace):
    def used_gemini_url(self, request_key: str, **env: str) -> str:
        request = self.store_request(prompt="hi", provider="gemini", apiKey=request_key)
        reply = {"candidates": [{"content": {"parts": [{"text": "ok"}]}}]}
        with patch.dict(os.environ, {**self.env, **env}, clear=True), \
                patch.object(vi_engine, "_http_json_post", return_value=reply) as post, \
                contextlib.redirect_stdout(io.StringIO()):
            vi_engine.main(["vi_engine.py", "ask", "--request-file", str(request)])
        return post.call_args.args[0]

    def test_key_from_settings_wins_over_the_environment(self) -> None:
        self.assertTrue(self.used_gemini_url(KEY, GEMINI_API_KEY="DUMMY-ENV").endswith(f"key={KEY}"))

    def test_environment_key_is_used_when_settings_are_blank(self) -> None:
        self.assertTrue(self.used_gemini_url("", GEMINI_API_KEY="DUMMY-ENV").endswith("key=DUMMY-ENV"))


FAKE_KLIPPER = textwrap.dedent("""\
    import subprocess, sys
    from gi.repository import Gio, GLib
    out, command = sys.argv[1], sys.argv[2:]
    node = Gio.DBusNodeInfo.new_for_xml(
        '<node><interface name="org.kde.klipper.klipper"><method name="setClipboardContents">'
        '<arg type="s" direction="in"/></method></interface></node>')
    loop = GLib.MainLoop()
    def on_call(conn, sender, path, iface, method, params, invocation):
        open(out, "w", encoding="utf-8").write(params.unpack()[0])
        invocation.return_value(None)
    def on_name(conn, name):
        child = subprocess.Popen(command)
        GLib.child_watch_add(GLib.PRIORITY_DEFAULT, child.pid, lambda *a: loop.quit())
    Gio.bus_own_name(Gio.BusType.SESSION, "org.kde.klipper", 0,
        lambda conn, name: conn.register_object("/klipper", node.interfaces[0], on_call, None, None),
        on_name, None)
    GLib.timeout_add_seconds(15, loop.quit)
    loop.run()
    """)


def has_gio() -> bool:
    return subprocess.run([sys.executable, "-c", "from gi.repository import Gio"],
                          capture_output=True, check=False).returncode == 0


class KlipperFallbackTests(Workspace):
    @unittest.skipUnless(shutil.which("dbus-run-session") and has_gio(), "needs dbus-run-session and python3-gobject")
    def test_copy_text_without_wl_copy_keeps_the_text_off_the_command_line(self) -> None:
        self.add_recorder("qdbus")
        request = self.store_request(text=OCR + " é🙂")
        received = self.root / "klipper.txt"
        service = self.root / "klipper.py"
        service.write_text(FAKE_KLIPPER, encoding="utf-8")
        env = {**self.env, "PATH": f"{self.bin}:/usr/bin:/bin"}
        proc = subprocess.run(
            [shutil.which("dbus-run-session"), "--", sys.executable, str(service), str(received),
             "/usr/bin/env", f"PATH={self.bin}", sys.executable, "-B", str(ENGINE),
             "copy-text", "--request-file", str(request)],
            env=env, capture_output=True, text=True, timeout=30, check=False,
        )
        self.assertEqual(json.loads(proc.stdout or "null"), {"ok": True, "action": "copy-text"}, proc.stderr)
        self.assertEqual(received.read_text(encoding="utf-8"), OCR + " é🙂")
        self.assertEqual(self.tool_calls(), [])

    def test_copy_text_without_any_clipboard_reports_an_error(self) -> None:
        self.env["DBUS_SESSION_BUS_ADDRESS"] = "unix:path=/nonexistent"
        request = self.store_request(text=OCR)
        out = json.loads(self.run_engine("copy-text", "--request-file", str(request)).stdout or "null")
        self.assertEqual((out["ok"], out["action"]), (False, "copy-text"))


class RecordingApi(http.server.BaseHTTPRequestHandler):
    def do_POST(self) -> None:
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.server.requests.append((self.headers["Authorization"], body["messages"][0]["content"][0]["text"]))
        reply = json.dumps({"choices": [{"message": {"content": "api answer"}}]}).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(reply)))
        self.end_headers()
        self.wfile.write(reply)

    def log_message(self, *args: object) -> None:
        pass


class WidgetTests(Workspace):
    @unittest.skipUnless(QMLTESTRUNNER, "qmltestrunner not found")
    def test_widget_keeps_secrets_out_of_names_and_command_lines(self) -> None:
        api = http.server.ThreadingHTTPServer(("127.0.0.1", 0), RecordingApi)
        api.requests = []
        threading.Thread(target=api.serve_forever, daemon=True).start()
        self.addCleanup(api.server_close)
        self.addCleanup(api.shutdown)
        argv_log = self.root / "argv.txt"
        self.add_script("python3", PYTHON_WRAPPER.format(python=sys.executable, log=argv_log))
        self.add_recorder("wl-copy")
        image = self.root / "crop.png"
        Image.new("RGB", (16, 16), "white").save(image)
        stage = self.root / "stage"
        subprocess.run([REPO_ROOT / "tests" / "qml" / "stage.sh", stage], check=True)
        shutil.copy(Path(__file__).with_name("tst_SecretTransport.qml"), stage)

        proc = subprocess.run(
            [QMLTESTRUNNER, "-input", str(stage / "tst_SecretTransport.qml")],
            env={**self.env,
                 "PATH": f"{self.bin}:/usr/bin:/bin",
                 "QT_QPA_PLATFORM": "offscreen",
                 "QT_QUICK_BACKEND": "software",
                 "QML_DISABLE_DISK_CACHE": "1",
                 "VI_TEST_API": f"http://127.0.0.1:{api.server_address[1]}/v1",
                 "VI_TEST_IMAGE": str(image)},
            capture_output=True, text=True, timeout=60, check=False,
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)

        # Everything the widget sent arrived intact (PROMPT is the text the QML test asks)...
        ocr_part = "\n\n[Extracted OCR Text]:\nDUMMY-OCR = a, b\nline 2"
        self.assertCountEqual(api.requests, [
            (f"Bearer {KEY}", PROMPT + ocr_part),
            (f"Bearer {KEY}", "DUMMY-PROMPT at the same time" + ocr_part),
        ])
        copied = [call["stdin"] for call in self.tool_calls() if "--type" not in call["argv"]]
        self.assertCountEqual(copied, [
            "DUMMY-OCR = a, b\nline 2", "DUMMY-WIFI-pass", *["DUMMY same text"] * 6,
            *[f"DUMMY {side} {i}" for side in ("left", "right") for i in range(4)],
        ])
        self.assertEqual(len(list((self.root / "pictures").rglob("vi-*.png"))), 1)

        # ...and none of it through a command line or a file left behind.
        argv = argv_log.read_text(encoding="utf-8")
        self.assertIn("vi_engine.py", argv)
        self.assertIn(" ask ", argv)
        self.assert_no_marker(argv)
        self.assert_no_marker(json.dumps([call["argv"] for call in self.tool_calls()]))
        # Only a widget removed before its engine started may leave a file (pruned later).
        left = [p.read_text(encoding="utf-8") for p in self.run_dir.rglob("*") if p.is_file()]
        self.assertEqual([text for text in left if "removed%20widget" not in text], [])


if __name__ == "__main__":
    unittest.main()
