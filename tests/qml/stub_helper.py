#!/usr/bin/env python3
"""Harmless stand-in for the Python helpers of the widgets in the staged test copy.

Each widget has its CONTROL directory; without it the stub does nothing, so tests of other things need
no preparation. The stub writes down its arguments in CONTROL/log, waits while CONTROL/hold or
CONTROL/hold-<first argument> is there, and prints what CONTROL/python.json has for its arguments, all
of them or the first alone.

As the Top Bar's bridge it also stays for `hold-view` and answers over HTTP from the same file, as the
real one. Each call is logged as `http [endpoint, values…]`; with CONTROL/break the connection then ends
without an answer.
"""

import http.server
import json
import os
import pathlib
import sys
import time

WIDGETS = {"trash_helper": "dock", "apps_scanner": "dock", "appmenu_bridge": "menu",
           "widgets_helper": "widgets", "theme_switcher": "theme", "suite_glass_sync": "theme"}
CONTROL = pathlib.Path("/tmp/macosglass-test-" + WIDGETS[pathlib.Path(__file__).stem])
HOLD_LIMIT_S = 20.0


def log(kind, words):
    with open(CONTROL / "log", "a", encoding="utf-8") as f:
        f.write(kind + " " + json.dumps(words, ensure_ascii=False) + "\n")


def answer(words):
    first = words[0].lstrip("-") if words else "status"
    deadline = time.monotonic() + HOLD_LIMIT_S
    while (CONTROL / "hold").exists() or (CONTROL / f"hold-{first}").exists():
        if time.monotonic() > deadline:
            break
        time.sleep(0.02)
    answers = json.loads((CONTROL / "python.json").read_text(encoding="utf-8"))
    return answers.get(" ".join(words), answers.get(first, {}))


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        words = [self.path.strip("/")] + [str(value) for value in payload.values()]
        log("http", words)
        if (CONTROL / "break").exists():
            self.close_connection = True
            return
        right = self.headers["X-Bridge-Token"] == "secret"
        body = json.dumps(answer(words)).encode()
        self.send_response(200 if right else 403)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def main():
    words = sys.argv[1:]
    if not CONTROL.is_dir():
        return
    log("python", words)
    command = words[0] if words else ""
    if command == "hold-view":
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        (CONTROL / f"holder-{words[1]}").write_text(str(server.server_address[1]))
        server.serve_forever()
    elif command == "bridge-endpoint":
        try:
            port = int((CONTROL / f"holder-{words[1]}").read_text())
            print(json.dumps({"ok": True, "port": port, "token": "secret"}))
        except (OSError, ValueError):
            print(json.dumps({"ok": False}))
    elif command == "release-view":
        (CONTROL / f"holder-{words[1]}").unlink(missing_ok=True)
        print(json.dumps({"ok": True}))
    else:
        print(json.dumps(answer(words), ensure_ascii=False))


if __name__ == "__main__":
    main()
