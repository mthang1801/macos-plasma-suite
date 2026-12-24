"""`widgets_helper.py` with the page of `$ANSWER` in place of the network.

The page ends with a line for its status, as the stub `curl` prints it. The
address that was asked for goes to `$ANSWER.address`.
"""

import io
import os
import runpy
import sys
import urllib.request


def urlopen(request, timeout):
    answer = os.environ["ANSWER"]
    with open(f"{answer}.address", "w", encoding="utf-8") as file:
        file.write(request.full_url)
    with open(answer, "rb") as file:
        page, _, status = file.read().rpartition(b"\n")
    if not status.startswith(b"2"):
        raise OSError(status)
    return io.BytesIO(page)


urllib.request.urlopen = urlopen
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
