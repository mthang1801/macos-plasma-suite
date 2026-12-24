"""The tests of test_secret_transport.py with macosglass-agent, and how the widget finds it.

Run: cargo build --manifest-path agent/Cargo.toml && python3 -m unittest discover -s tests/visualintelligence
Needs $MACOSGLASS_AGENT or a build in agent/target, curl, and for the widget qmltestrunner and dbus-daemon.
"""

from __future__ import annotations

import http.server
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import threading
import time
import unittest

from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent))

import test_secret_transport as base  # noqa: E402

BUILDS = [base.REPO_ROOT / "agent" / "target" / kind / "macosglass-agent" for kind in ("debug", "release")]
PROGRAM = os.environ.get("MACOSGLASS_AGENT") or next((str(path) for path in BUILDS if path.exists()), "")

BUS = """\
<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <type>session</type>
  <listen>unix:path={path}</listen>
  <auth>EXTERNAL</auth>
  <policy context="default">
    <allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/>
  </policy>
</busconfig>
"""


@unittest.skipUnless(PROGRAM and shutil.which("curl"), "needs macosglass-agent and curl")
class AgentRequestTests(base.EngineRequestTests):
    def setUp(self) -> None:
        super().setUp()
        self.env["DBUS_SESSION_BUS_ADDRESS"] = "unix:path=/nonexistent"
        (self.bin / "curl").symlink_to(shutil.which("curl"))

    def run_engine(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [PROGRAM, "vision", *args],
            env=self.env, capture_output=True, text=True, timeout=20, check=False,
        )

    def test_unread_requests_are_pruned(self) -> None:
        old = self.store_request(apiKey=base.KEY)
        os.utime(old, (time.time() - 3600,) * 2)
        fresh = old.with_name("request-fresh.ini")
        fresh.write_text("[General]\n", encoding="ascii")
        self.run_engine("capture")
        self.assertFalse(old.exists())
        self.assertTrue(fresh.exists())


@unittest.skipUnless(PROGRAM and base.QMLTESTRUNNER and shutil.which("dbus-daemon") and base.has_gio(),
                     "needs macosglass-agent, qmltestrunner, dbus-daemon and python3-gobject")
class AgentWidgetTests(base.Workspace):
    def setUp(self) -> None:
        super().setUp()
        self.api = http.server.ThreadingHTTPServer(("127.0.0.1", 0), base.RecordingApi)
        self.api.requests = []
        threading.Thread(target=self.api.serve_forever, daemon=True).start()
        self.addCleanup(self.api.server_close)
        self.addCleanup(self.api.shutdown)
        self.python_log = self.root / "python.txt"
        self.agent_log = self.root / "agent.txt"
        self.add_script("python3", base.PYTHON_WRAPPER.format(python=sys.executable, log=self.python_log))
        self.add_script("agent", base.PYTHON_WRAPPER.format(python=PROGRAM, log=self.agent_log))
        self.add_recorder("wl-copy")
        # What the tests use, and nothing that could take a picture of the screen.
        for tool in ("sh", "tr", "cat", "printenv", "curl", "sleep"):
            (self.bin / tool).symlink_to(shutil.which(tool))
        self.image = self.root / "crop.png"
        Image.new("RGB", (400, 300), "white").save(self.image)
        self.stage = self.root / "stage"
        subprocess.run([base.REPO_ROOT / "tests" / "qml" / "stage.sh", self.stage], check=True)
        for name in ("tst_SecretTransport.qml", "tst_AgentTransport.qml"):
            shutil.copy(Path(__file__).with_name(name), self.stage)
        config = self.root / "bus.conf"
        config.write_text(BUS.format(path=self.root / "bus"), encoding="utf-8")
        self.start(["dbus-daemon", f"--config-file={config}", "--nofork"], self.root / "bus")
        self.env.update({
            "DBUS_SESSION_BUS_ADDRESS": f"unix:path={self.root / 'bus'}",
            "QT_QPA_PLATFORM": "offscreen",
            "QT_QUICK_BACKEND": "software",
            "QML_DISABLE_DISK_CACHE": "1",
            "VI_TEST_API": f"http://127.0.0.1:{self.api.server_address[1]}/v1",
            "VI_TEST_IMAGE": str(self.image),
        })

    def start(self, command: list[str], sign: Path) -> None:
        """Until the file `sign` is there; ends with the test."""
        process = subprocess.Popen([shutil.which(command[0]) or command[0], *command[1:]],
                                   env={**self.env, "PATH": "/usr/bin:/bin"})
        self.addCleanup(process.wait)
        self.addCleanup(process.terminate)
        for _ in range(200):
            if sign.exists():
                return
            time.sleep(0.05)
        self.fail(f"{command[0]} did not start")

    def publish(self, program: str) -> None:
        control = self.root / "control"
        control.mkdir()
        (control / "agent.json").write_text(json.dumps({"seq": 1, "tools": {"Program": program}}), encoding="utf-8")
        fake = base.REPO_ROOT / "tests" / "qml" / "fake_agent.py"
        self.start([sys.executable, "-B", str(fake), "--objects", str(control)], control / "agent.pid")

    def run_qml(self, name: str, *functions: str) -> None:
        proc = subprocess.run(
            [base.QMLTESTRUNNER, "-input", str(self.stage / f"tst_{name}.qml"),
             *(f"{name}::{function}" for function in functions)],
            env=self.env, capture_output=True, text=True, timeout=60, check=False,
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertNotRegex(proc.stdout + proc.stderr, "TypeError|ReferenceError")
        # Nothing secret in a command line, nor in a file that stays.
        for log in (self.python_log, self.agent_log):
            if log.exists():
                self.assert_no_marker(log.read_text(encoding="utf-8"))
        self.assert_no_marker(json.dumps([call["argv"] for call in self.tool_calls()]))
        left = [p.read_text(encoding="utf-8") for p in self.run_dir.rglob("*.ini")]
        self.assertEqual([text for text in left if "removed%20widget" not in text], [])

    def copied(self) -> list[str]:
        return [call["stdin"] for call in self.tool_calls() if "--type" not in call["argv"]]

    def test_the_unchanged_tests(self) -> None:
        self.publish(str(self.bin / "agent"))
        self.run_qml("SecretTransport")
        ocr = "DUMMY-OCR = a, b\nline 2"
        self.assertCountEqual(self.api.requests, [
            (f"Bearer {base.KEY}", f"{prompt}\n\n[Extracted OCR Text]:\n{ocr}")
            for prompt in (base.PROMPT, "DUMMY-PROMPT at the same time")
        ])
        self.assertCountEqual(self.copied(), [
            ocr, "DUMMY-WIFI-pass", *["DUMMY same text"] * 6,
            *[f"DUMMY {side} {i}" for side in ("left", "right") for i in range(4)],
        ])
        self.assertEqual(len(list((self.root / "pictures").rglob("vi-*.png"))), 1)
        self.assertIn(" vision ask ", self.agent_log.read_text(encoding="utf-8"))

    def test_no_python_is_started(self) -> None:
        self.publish(str(self.bin / "agent"))
        self.run_qml("AgentTransport", "test_all_with_the_agent")
        self.assertFalse(self.python_log.exists(), self.python_log.exists() and self.python_log.read_text())
        log = self.agent_log.read_text(encoding="utf-8")
        for action in ("langs", "analyze", "copy-text", "copy-image", "save-image", "ask", "capture"):
            self.assertIn(f"agent vision {action}", log)
        self.assertEqual(self.api.requests, [(f"Bearer {base.KEY}", "DUMMY-PROMPT")])

    def test_older_program(self) -> None:
        self.add_script("agent", "#!/bin/sh\nexit 2\n")
        self.publish(str(self.bin / "agent"))
        self.check_python_answers()

    def test_program_is_gone(self) -> None:
        self.publish(str(self.root / "gone"))
        self.check_python_answers()

    def check_python_answers(self) -> None:
        self.run_qml("AgentTransport", "test_python_answers")
        self.assertEqual(self.copied(), ["DUMMY text"])
        self.assertEqual(self.api.requests, [(f"Bearer {base.KEY}", "DUMMY-PROMPT")])

    def test_agent_comes_later(self) -> None:
        recorder = self.bin / "wl-copy"
        recorder.rename(self.bin / "slow-wl-copy")
        # Until the second one is there; `wl-copy` may take 3 seconds.
        self.add_script("wl-copy", f"#!/bin/sh\n'{self.bin}/slow-wl-copy'\n"
                                   f"[ -s '{self.agent_log}' ] || sleep 2.5\n")
        late = threading.Timer(1.2, self.publish, [str(self.bin / "agent")])
        late.start()
        self.addCleanup(late.join)
        self.run_qml("AgentTransport", "test_agent_comes_later")
        self.assertEqual(self.copied(), ["DUMMY before", "DUMMY after"])
        self.assertIn("vi_engine.py", self.python_log.read_text(encoding="utf-8"))
        self.assertIn("agent vision copy-text", self.agent_log.read_text(encoding="utf-8"))

    def test_widget_removed(self) -> None:
        self.publish(str(self.bin / "agent"))
        self.run_qml("AgentTransport", "test_removed_with_the_agent")


if __name__ == "__main__":
    unittest.main()
