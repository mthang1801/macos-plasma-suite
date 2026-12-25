#!/usr/bin/env python3
"""scenes.py SCENE THEME, run inside the private session by record.sh."""
import json
import os
import subprocess
import sys
import time

from stage import BENCH, HERE, Stage


def start_service(state="new", consent=True):
    env = dict(os.environ, DEMO_STATE=state, DEMO_CONSENT="yes" if consent else "no")
    with open(BENCH + "/service.log", "w") as log:
        return subprocess.Popen([sys.executable, "-B", HERE + "/service.py"], env=env, stdout=log, stderr=log)


def screen_width():
    scale = float(os.environ.get("SCALE", "1.25"))
    return int(int(os.environ.get("SCREEN_W", "1920")) / scale)


def around(width, height):
    """A rectangle at the top, centred like the Island."""
    return (screen_width() - width) // 2, 0, width, height


def picture_of(theme):
    suffix = "_dark" if theme == "dark" else ""
    return os.path.expanduser(
        "~/.local/share/wallpaper-archive/usr/share/wallpapers/Plasma-Tahoe/contents/images%s/3840x2160.jpg" % suffix)


def wallpaper(stage, theme):
    stage.run("plasma-apply-wallpaperimage", picture_of(theme))


def change_theme(stage, theme):
    """The desktop changes to the suite's other theme."""
    suffix = "Dark" if theme == "dark" else "Light"
    stage.together(["plasma-apply-colorscheme", "MacSequoia" + suffix],
                   ["plasma-apply-desktoptheme", "MacSequoia-" + suffix],
                   ["plasma-apply-wallpaperimage", picture_of(theme)])


def open_island(stage):
    """The driver opens the tab; wait until it has drawn."""
    stage.find("aiComposer", wait=25)
    time.sleep(1.5)


# ---- the clips ----
# The pointer rests here at both ends of a looping clip.
def rest_place():
    return screen_width() // 2 + 150, 300


def capsule():
    return screen_width() // 2, 16


def open_by_hand(stage):
    """A click on the capsule opens the Island, one on "AI" shows the tab."""
    stage.move(*capsule())
    stage.press(0.25)
    time.sleep(0.9)
    x, y = stage.island()[:2]
    stage.move(x + 362, y + 42)
    stage.press(0.25)
    stage.find("aiComposer")
    time.sleep(0.5)


def main_clip(stage, theme):
    start_service("new")
    time.sleep(6)
    wallpaper(stage, theme)
    time.sleep(3)
    stage.move(*rest_place())
    stage.record("main", around(500, 500))
    time.sleep(0.1)
    open_by_hand(stage)

    # A question with a file named by "@".
    stage.click("aiComposer", dx=0.9, dy=0.25, after=0.15)
    stage.type("Lập kế hoạch ôn thi theo đề cương @de", 28)
    stage.find("aiMentionRow")
    time.sleep(0.6)
    stage.click("aiMentionRow", 0)
    stage.find("aiAttachmentCard")
    time.sleep(0.4)
    stage.click("aiSend", after=0)
    stage.answered()
    time.sleep(0.9)

    # Another model for what comes next.
    stage.click("aiModelChip", after=0.2)
    stage.find("aiModelRow")
    time.sleep(0.4)
    stage.click("aiModelRow", 0, after=0)
    time.sleep(0.6)

    # The list, and on with an old conversation.
    stage.click("aiHeaderHistory")
    stage.find("aiHistoryRow")
    time.sleep(0.9)
    stage.click("aiHistoryRowTitle", label="Họp nhóm thiết kế", dx=0.3)
    stage.find("aiComposer")
    time.sleep(0.6)
    stage.click("aiComposer", dx=0.9, dy=0.25, after=0.15)
    stage.type("Soạn tin nhắn gửi cả nhóm", 28)
    time.sleep(0.2)
    stage.click("aiSend", after=0)
    stage.answered()
    time.sleep(1.1)

    # Light, then dark again, closed: the loop starts where it ends.
    change_theme(stage, "light")
    time.sleep(1.0)
    change_theme(stage, "dark")
    time.sleep(0.4)
    stage.key("Escape")
    time.sleep(0.4)
    stage.move(*rest_place())
    time.sleep(0.4)
    stage.stop()


def invented_map(path):
    """The picture that is pasted: a little town map, drawn here."""
    from PIL import Image, ImageDraw
    im = Image.new("RGB", (480, 320), "#e8efe0")
    d = ImageDraw.Draw(im)
    d.ellipse((150, 90, 330, 210), fill="#8fc3ea")
    for line in ((0, 250, 480, 190), (90, 0, 200, 320), (300, 0, 420, 320), (0, 60, 480, 100)):
        d.line(line, fill="#ffffff", width=18)
    for x, y, colour in ((110, 70, "#e5484d"), (360, 130, "#f5a623"), (230, 260, "#2f9e63")):
        d.ellipse((x - 17, y - 17, x + 17, y + 17), fill=colour, outline="#ffffff", width=5)
    im.save(path)


def composer_clip(stage, theme):
    start_service("new", consent=False)
    invented_map(BENCH + "/map.png")
    with open(BENCH + "/map.png", "rb") as picture:
        clipboard = subprocess.Popen(["wl-copy", "--foreground", "-t", "image/png"], stdin=picture)
    wallpaper(stage, theme)
    open_island(stage)
    stage.move(*rest_place())
    stage.record("composer", around(500, 500))
    time.sleep(0.2)

    # What "+" offers, and the folders that "@" looks through.
    stage.click("aiAttach", after=0.9)
    stage.choose("Thư mục cho @", after=0)
    stage.find("aiFolderRow")
    time.sleep(1.4)
    stage.key("Escape")
    time.sleep(0.3)

    stage.click("aiComposer", dx=0.9, dy=0.25, after=0.15)
    stage.type("Gợi ý ba ngày ở Đà Lạt @", 26)
    stage.find("aiMentionRow")
    time.sleep(1.1)
    stage.type("lich", 10)
    time.sleep(0.6)
    stage.click("aiMentionRow", 0)
    stage.find("aiAttachmentCard")
    time.sleep(0.6)
    stage.chord("Control", "v")  # a picture from the clipboard
    stage.find("aiAttachmentCard", 1)
    time.sleep(1.2)

    stage.click("aiSend", after=0)
    stage.find("aiShareNotice")
    time.sleep(2.2)
    stage.click("aiShareConfirm", after=0)
    stage.until(lambda: stage.has("aiStopGlyph"), "a running answer")
    stage.move(*stage.centre("aiSend"))
    time.sleep(1.6)
    stage.press(0.1)
    stage.until(lambda: not stage.has("aiStopGlyph"), "the stopped answer")
    time.sleep(2.0)

    stage.click("aiHeaderNew", after=0.5)
    stage.move(*rest_place())
    time.sleep(0.4)
    stage.stop()
    clipboard.terminate()


def taller(stage, more):
    """The corner is dragged down: the panel grows as far as it is pulled."""
    x, y, w, h = stage.island()
    stage.drag(x + w - 12, y + h - 28, x + w - 12, y + h - 28 + more)


def row_menu(stage, title):
    """The "..." of the row with this title."""
    x, y, w, h = stage.find("aiHistoryRowTitle", label=title)
    stage.hover(x + w * 0.5, y + h, 0.3)
    stage.click("aiHistoryRowMore", after=0.7)


def history_clip(stage, theme):
    start_service("talk")
    wallpaper(stage, theme)
    open_island(stage)
    taller(stage, 190)
    stage.move(*rest_place())
    stage.record("history", around(648, 680))  # as wide as the save dialog
    time.sleep(0.2)

    stage.click("aiHeaderHistory")
    stage.find("aiHistoryRow")
    time.sleep(1.3)
    x, y, w, h = stage.find("aiHistoryRow", 1)
    stage.hover(x + w * 0.6, y + h, 0.1)
    stage.scroll(14)
    time.sleep(1.0)
    stage.scroll(-14)
    time.sleep(0.5)

    stage.click("aiHistorySearchInput", dx=0.6)
    stage.type("phở", 9)
    time.sleep(1.2)
    stage.click("aiHistorySearchClear", after=0.6)

    row_menu(stage, "Thực đơn cho cả tuần")
    stage.choose("Đổi tên")
    stage.find("aiHistoryRenameInput")
    time.sleep(0.4)
    stage.chord("Control", "a")
    stage.type("Thực đơn tuần sau Tết", 24)
    time.sleep(0.4)
    stage.key("Return")
    stage.find("aiHistoryRowTitle", label="tuần sau Tết")
    time.sleep(1.0)

    row_menu(stage, "Dịch thư mời họp")
    stage.choose("Ghim", after=1.4)

    stage.click("aiHeaderMore", after=0.7)
    stage.choose("Chọn nhiều", after=0.5)
    for title in ("Kế hoạch bản tin", "Họp nhóm thiết kế", "Thực đơn tuần sau"):
        stage.click("aiHistoryRowTitle", label=title, dx=0.3, after=0.2)
    time.sleep(0.7)
    stage.click("aiHistoryBarDownload", after=0)
    x, y, w, h = stage.dialog()
    time.sleep(1.6)
    stage.move(x + w - 138, y + h - 23)  # "Lưu"
    stage.press(0.3)
    stage.said("export:")
    stage.find("aiExportStrip")
    time.sleep(3.2)
    stage.click("aiHeaderBack", after=1.0)
    stage.move(*rest_place())
    time.sleep(0.4)
    stage.stop()


def models_clip(stage, theme):
    start_service("talk")
    wallpaper(stage, theme)
    open_island(stage)
    stage.move(*rest_place())
    stage.record("models", around(500, 500))
    time.sleep(0.2)

    stage.click("aiModelChip", after=0.2)
    stage.find("aiModelRow")
    time.sleep(1.3)
    stage.click("aiModelRow", 1, after=1.2)
    stage.click("aiModelChip", after=0.2)
    stage.find("aiEffortCell")
    time.sleep(0.6)
    stage.click("aiEffortCell", 2, after=1.4)
    if stage.has("aiModelMenu"):
        stage.key("Escape")
        time.sleep(0.4)

    stage.click("aiMic", after=0)
    stage.find("aiRecorder")
    time.sleep(3.2)
    stage.click("aiRecordDone", after=0)
    stage.find("aiAttachmentCard")
    time.sleep(1.0)
    stage.click("aiItemPlay", after=0)
    time.sleep(4.5)
    stage.click("aiItemRemove", after=1.0)

    stage.click("aiModelChip", after=0.6)
    stage.click("aiModelReset", after=1.2)
    stage.move(*rest_place())
    time.sleep(0.4)
    stage.stop()


# ---- the pictures (SCALE=1) ----
def window_shot(stage, name):
    stage.move(screen_width() // 2 + 500, 300)  # outside the picture
    time.sleep(1.5)
    x, y, w, h = stage.island()
    stage.snap(name, (x - 12, 0, w + 24, y + h + 12))


def pictures(stage, theme):
    start_service("short")
    wallpaper(stage, theme)
    open_island(stage)
    window_shot(stage, "island-ai-" + theme)
    stage.click("aiHeaderHistory")
    stage.find("aiHistoryRow")
    window_shot(stage, "island-ai-history-" + theme)


def large(stage, theme):
    start_service("long")
    wallpaper(stage, theme)
    open_island(stage)
    stage.click("aiComposer", dx=0.9, dy=0.25)
    x, y, w, h = stage.island()
    stage.drag(x + w - 12, y + h - 28, x + w + 260, y + h + 500)
    print("largest", stage.island(), "tab", stage.find("aiTrialLoader"), flush=True)
    window_shot(stage, "island-ai-600x800")


SCENES = {"main": main_clip, "composer": composer_clip, "history": history_clip, "models": models_clip,
          "pictures": pictures, "large": large}


def main():
    scene, theme = sys.argv[1], sys.argv[2]
    SCENES[scene](Stage(), theme)


if __name__ == "__main__":
    main()
