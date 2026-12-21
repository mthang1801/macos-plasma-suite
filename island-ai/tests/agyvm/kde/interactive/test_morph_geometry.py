#!/usr/bin/env python3
"""Structural regression check for IslandMorphWindow.qml geometry expressions."""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[5]
MORPH = ROOT / "plasmoids/island/contents/ui/IslandMorphWindow.qml"
POPUP = ROOT / "plasmoids/island/contents/ui/IslandPopup.qml"
MAIN = ROOT / "plasmoids/island/contents/ui/main.qml"
TOKENS = ROOT / "plasmoids/island/contents/ui/shared/GlassTokens.qml"
QA_CYCLES = ROOT / "island-ai/tests/agyvm/kde/cycles/qa-cycles"
text = MORPH.read_text(encoding="utf-8")
popup_text = POPUP.read_text(encoding="utf-8")
main_text = MAIN.read_text(encoding="utf-8")
tokens_text = TOKENS.read_text(encoding="utf-8")
qa_text = QA_CYCLES.read_text(encoding="utf-8")


def extract_brace_block(src: str, header_pattern: str) -> str | None:
    m = re.search(header_pattern, src, re.MULTILINE)
    if not m:
        return None
    brace_start = src.find("{", m.start())
    if brace_start < 0:
        return None
    depth = 0
    in_str = False
    escape = False
    i = brace_start
    while i < len(src):
        ch = src[i]
        if in_str:
            if escape:
                escape = False
            elif ch == "\\":
                escape = True
            elif ch == '"':
                in_str = False
        else:
            if ch == '"':
                in_str = True
            elif ch == "/" and i + 1 < len(src) and src[i + 1] == "/":
                nl = src.find("\n", i)
                i = len(src) if nl < 0 else nl
            elif ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    return src[m.start():i + 1]
        i += 1
    return None


failures: list[str] = []

required_morph = [
    'readonly property bool popupSettled: morphWin.visible && morphWin.isExpanded && morphWin.morphSettled',
    'readonly property bool aiResizable: resolvedTab === "ai"',
    'readonly property int clampedPopupWidth: Math.max(300, Math.min(440, popupWidth))',
    'readonly property int naturalExpandedWidth: clampedPopupWidth + (Glass.GlassTokens.paddingMenu * 2) + 8',
    'readonly property int naturalExpandedHeight: Math.max(156, Math.round(contentCol.implicitHeight) + 28)',
    'readonly property int clampedExpandedWidth: aiResizable ? Math.round(aiResizeModel.effectiveWidth) : naturalExpandedWidth',
    'readonly property int shadowPad: 16',
    'readonly property int targetExpandedHeight: aiResizable ? Math.round(aiResizeModel.effectiveHeight) : naturalExpandedHeight',
    'readonly property int targetWindowWidth: clampedExpandedWidth + (shadowPad * 2)',
    'readonly property int targetWindowHeight: Math.max(400, targetExpandedHeight + (shadowPad * 2))',
    'property rect availableScreenRect: Qt.rect(0, 0, 0, 0)',
    'desktopAvailableWidth',
    'desktopAvailableHeight',
    'enabled: morphWin.animEnabled && !aiResizeModel.dragging',
    'aiResizeModel.reset()',
    'AiResizeHandles {',
    'active: morphWin.aiResizable && morphWin.popupSettled',
    'windowOriginX: morphWin.anchorLeftX',
    'width: morphWin.isExpanded ? morphWin.clampedExpandedWidth : morphWin.collapsedWidth',
    'height: morphWin.isExpanded ? morphWin.targetExpandedHeight : morphWin.collapsedHeight',
    'radius: morphWin.isExpanded ? 24 : (morphWin.collapsedHeight / 2)',
    'anchors.horizontalCenterOffset: morphWin.isExpanded ? 0 : morphWin.collapsedCenterOffsetX',
    'const nonAiWinW = naturalExpandedWidth + (shadowPad * 2);',
]
for line in required_morph:
    if line not in text:
        failures.append(f"missing in IslandMorphWindow.qml: {line}")

# Declarative window width/height must fall back directly to targetWindowWidth/Height on non-AI tabs.
if not re.search(
    r"^\s*width:\s*aiResizable\s*\?[^:\n]+:\s*targetWindowWidth\s*$",
    text,
    re.MULTILINE,
):
    failures.append("Window width must be declaratively bound to targetWindowWidth when !aiResizable")

if not re.search(
    r"^\s*height:\s*aiResizable\s*\?[^:\n]+:\s*targetWindowHeight\s*$",
    text,
    re.MULTILINE,
):
    failures.append("Window height must be declaratively bound to targetWindowHeight when !aiResizable")

# Must not imperatively overwrite morphWin.width / morphWin.height (which breaks declarative bindings).
if re.search(r"\bmorphWin\.(?:width|height)\s*=", text):
    failures.append("imperative assignment to morphWin.width/height breaks declarative non-AI bindings")

# Per-frame coalesced commit on GUI thread + flush on hide.
if not re.search(r"\bonAfterAnimating\s*:", text):
    failures.append("missing GUI-thread per-frame commit handler onAfterAnimating")

vis_block = extract_brace_block(text, r"\bonVisibleChanged\s*:")
if not vis_block or "_sizeCommitPending" not in vis_block or "applyPendingWindowGeometry" not in vis_block:
    failures.append("missing onVisibleChanged handler flushing _sizeCommitPending when hidden")

# scheduleWindowGeometryCommit and applyPendingWindowGeometry must be no-ops on non-AI tabs.
sched_block = extract_brace_block(text, r"\bfunction\s+scheduleWindowGeometryCommit\s*\(")
if not sched_block or not re.search(r"if\s*\(\s*!aiResizable\s*\)\s*\{\s*return;\s*\}", sched_block):
    failures.append("scheduleWindowGeometryCommit must return immediately when !aiResizable")

apply_block = extract_brace_block(text, r"\bfunction\s+applyPendingWindowGeometry\s*\(")
if not apply_block or not re.search(r"if\s*\(\s*!aiResizable\s*\)\s*\{\s*return;\s*\}", apply_block):
    failures.append("applyPendingWindowGeometry must return immediately when !aiResizable")

# Handles must never be active during open/close morph (requires popupSettled, not bare isExpanded).
if re.search(r"active:\s*morphWin\.aiResizable\s*&&\s*morphWin\.isExpanded\s*&&\s*morphWin\.visible", text):
    failures.append("AiResizeHandles.active uses isExpanded && visible instead of popupSettled (active during open morph)")

# main.qml must supply Plasma's availableScreenRect to morphOverlay (panels on Wayland).
morph_inst = extract_brace_block(main_text, r"\bIslandMorphWindow\s*\{")
if not morph_inst or "availableScreenRect: root.availableScreenRect" not in morph_inst:
    failures.append("main.qml IslandMorphWindow must bind availableScreenRect: root.availableScreenRect")

# Verify contentWrapper keeps fixed expanded dimensions.
cw_block = extract_brace_block(text, r"\bItem\s*\{\s*\n\s*id:\s*contentWrapper\b")
if not cw_block:
    failures.append("missing contentWrapper block")
else:
    for req in ("width: morphWin.clampedExpandedWidth", "height: morphWin.targetExpandedHeight"):
        if req not in cw_block:
            failures.append(f"contentWrapper missing: {req}")

# Verify contentCol keeps production margins, spacing, and non-AI implicitHeight fallback.
cc_block = extract_brace_block(text, r"\bColumnLayout\s*\{\s*\n\s*id:\s*contentCol\b")
if not cc_block:
    failures.append("missing contentCol block")
else:
    for req in (
        "anchors.leftMargin: 12",
        "anchors.rightMargin: 12",
        "anchors.topMargin: 6",
        "spacing: 8",
        ": contentCol.implicitHeight",
    ):
        if req not in cc_block:
            failures.append(f"contentCol missing: {req}")

# Verify openFromAnchor keeps exact non-AI anchorLeftX expression.
open_block = extract_brace_block(text, r"\bfunction\s+openFromAnchor\s*\(")
if not open_block:
    failures.append("missing openFromAnchor function")
else:
    for req in (
        "const maxLeft = Math.max(0, Math.round(effScreenW - morphWin.targetWindowWidth));",
        "anchorLeftX = Math.max(0, Math.min(maxLeft, Math.round(pillCenterX - (morphWin.targetWindowWidth / 2))));",
    ):
        if req not in open_block:
            failures.append(f"openFromAnchor non-AI path missing: {req}")

# Verify each of the five production modules keeps its exact geometry and visibility contract.
expected_modules = [
    ("NowPlayingModule", 'visible: morphWin.enableMedia && morphWin.resolvedTab === "media"'),
    ("LiveActivityModule", 'visible: morphWin.enableLive && morphWin.resolvedTab === "live"'),
    ("PrivacyModule", 'visible: morphWin.enablePrivacy && morphWin.resolvedTab === "privacy"'),
    ("TimerModule", 'visible: morphWin.enableTimer && morphWin.resolvedTab === "timer"'),
    ("DropShelfModule", 'visible: morphWin.enableShelf && morphWin.resolvedTab === "shelf"'),
]
forbidden_in_modules = (
    "aiResizeModel",
    "aiResizable",
    "Layout.fillHeight",
    "Layout.preferredWidth",
    "Layout.preferredHeight",
    "Layout.minimumWidth",
    "Layout.minimumHeight",
    "Layout.maximumWidth",
    "Layout.maximumHeight",
    "implicitWidth:",
    "implicitHeight:",
)
for mod, vis_expr in expected_modules:
    block = extract_brace_block(text, rf"\b{mod}\s*\{{")
    if not block:
        failures.append(f"missing module block: {mod}")
        continue
    if vis_expr not in block:
        failures.append(f"{mod} visibility expression changed (expected: {vis_expr})")
    if "Layout.fillWidth: true" not in block:
        failures.append(f"{mod} missing Layout.fillWidth: true")
    if re.search(r"^\s*(?:width|height)\s*:", block, re.MULTILINE):
        failures.append(f"{mod} must not set explicit width/height")
    for forbidden in forbidden_in_modules:
        if forbidden in block:
            failures.append(f"{mod} must not reference {forbidden}")

# Ensure braces are balanced (ignoring // comments and double-quoted strings).
def check_balanced(src: str, label: str) -> None:
    depth = 0
    for i, line in enumerate(src.splitlines(), 1):
        cleaned = re.sub(r'"(?:\\.|[^"\\])*"', '""', line)
        cleaned = re.sub(r"//.*$", "", cleaned)
        depth += cleaned.count("{") - cleaned.count("}")
        if depth < 0:
            failures.append(f"unmatched closing brace in {label} at line {i}")
            return
    if depth != 0:
        failures.append(f"unbalanced braces in {label}: final depth={depth}")


# main.qml fullRepresentation non-AI lock and AI-only resize guards.
if "readonly property int paddingMenu: 6" not in tokens_text:
    failures.append("GlassTokens.qml paddingMenu changed (expected 6; update tst_PopupResize.qml)")

full_block = extract_brace_block(main_text, r"\bfullRepresentation:\s*Item\s*\{")
if not full_block:
    failures.append("missing fullRepresentation block in main.qml")
else:
    required_full = [
        'readonly property int bodyWidth: root.inPanel',
        'readonly property int bodyHeight: root.inPanel',
        'implicitWidth: bodyWidth',
        'implicitHeight: bodyHeight',
        'Layout.preferredWidth: bodyWidth',
        'Layout.preferredHeight: bodyHeight',
        'readonly property int aiPreviewChromeWidth: root.inPanel ? 0 : (previewMargin * 2)',
        'readonly property int aiPreviewChromeHeight: root.inPanel ? 0 : (previewStrip.implicitHeight + 10 + previewMargin * 2)',
        'readonly property var popupHostWindow: (root.inPanel && popupCardItem) ? popupCardItem.hostWindow : null',
        'readonly property int aiWindowPadWidth:',
        'readonly property int aiWindowPadHeight:',
        'popupCardItem !== null',
        'popupCardItem.resolvedTab === "ai"',
        'AiResizeModel {',
        'id: popupAiResizeModel',
        'minWidth: Math.max(1, Math.round(fullRoot.bodyWidth))',
        'minHeight: Math.max(1, Math.round(fullRoot.bodyHeight))',
        'maxWidth: 600 + fullRoot.aiPreviewChromeWidth',
        'maxHeight: 800 + fullRoot.aiPreviewChromeHeight',
        'availableWidth: Math.max(0, fullRoot.aiAvailableWidth - fullRoot.aiWindowPadWidth)',
        'availableHeight: Math.max(0, fullRoot.aiAvailableHeight - fullRoot.aiWindowPadHeight)',
        'onUpperWidthChanged: if (fullRoot.aiPopupActive) fullRoot.syncLayoutBounds()',
        'onUpperHeightChanged: if (fullRoot.aiPopupActive) fullRoot.syncLayoutBounds()',
        'Layout.fillWidth: fullRoot.aiPopupActive',
        'Layout.fillHeight: fullRoot.aiPopupActive',
    ]
    for req in required_full:
        if req not in full_block:
            failures.append(f"missing in main.qml fullRepresentation: {req}")
    if "aiChromeWidth" in full_block or "aiChromeHeight" in full_block:
        failures.append("main.qml must cap popup body at 600x800 (do not add paddingMenu*2 via aiChromeWidth/Height)")

    sync_block = extract_brace_block(full_block, r"\bfunction\s+syncLayoutBounds\s*\(")
    if not sync_block:
        failures.append("missing syncLayoutBounds in main.qml")
    else:
        for req in (
            "const minW = w;",
            "const minH = h;",
            "const maxW = aiPopupActive ? Math.max(minW, Math.round(popupAiResizeModel.upperWidth)) : minW;",
            "const maxH = aiPopupActive ? Math.max(minH, Math.round(popupAiResizeModel.upperHeight)) : minH;",
            "if (!aiPopupActive && popupCardItem) {",
            "popupCardItem.scheduleWindowSizeSync();",
        ):
            if req not in sync_block:
                failures.append(f"main.qml syncLayoutBounds missing: {req}")

# IslandPopup.qml non-AI sizing lock and AI-only fill/sync guards.
required_popup = [
    'readonly property bool aiResizable: resolvedTab === "ai"',
    'implicitWidth: mainCol.implicitWidth + (Glass.GlassTokens.paddingMenu * 2)',
    'implicitHeight: mainCol.implicitHeight + (Glass.GlassTokens.paddingMenu * 2)',
    'onChildrenChanged: popupRoot.syncAiLoaderLayout()',
    'found.Layout.fillHeight = popupRoot.aiResizable;',
]
for req in required_popup:
    if req not in popup_text:
        failures.append(f"missing in IslandPopup.qml: {req}")

popup_desired = extract_brace_block(popup_text, r"\bfunction\s+desiredWindowSize\s*\(")
if not popup_desired or not re.search(r"if\s*\(\s*aiResizable\s*\|\|\s*!w\s*\|\|\s*!attachWindowGlass\s*\|\|\s*!w\.visible\s*\)", popup_desired):
    failures.append("IslandPopup.qml desiredWindowSize must return null when aiResizable")

popup_main_col = extract_brace_block(popup_text, r"\bColumnLayout\s*\{\s*\n\s*id:\s*mainCol\b")
if not popup_main_col:
    failures.append("missing mainCol block in IslandPopup.qml")
else:
    for req in (
        "anchors.left: parent.left",
        "anchors.top: parent.top",
        "anchors.margins: Glass.GlassTokens.paddingMenu",
        ": popupRoot.clampedPopupWidth",
        ": mainCol.implicitHeight",
    ):
        if req not in popup_main_col:
            failures.append(f"IslandPopup.qml mainCol missing: {req}")

forbidden_in_popup_modules = tuple(f for f in forbidden_in_modules if f != "Layout.preferredWidth")
for mod, vis_expr in [
    ("NowPlayingModule", 'visible: popupRoot.enableMedia && popupRoot.resolvedTab === "media"'),
    ("LiveActivityModule", 'visible: popupRoot.enableLive && popupRoot.resolvedTab === "live"'),
    ("PrivacyModule", 'visible: popupRoot.enablePrivacy && popupRoot.resolvedTab === "privacy"'),
    ("TimerModule", 'visible: popupRoot.enableTimer && popupRoot.resolvedTab === "timer"'),
    ("DropShelfModule", 'visible: popupRoot.enableShelf && popupRoot.resolvedTab === "shelf"'),
]:
    block = extract_brace_block(popup_text, rf"\b{mod}\s*\{{")
    if not block:
        failures.append(f"missing module block in IslandPopup.qml: {mod}")
        continue
    if vis_expr not in block:
        failures.append(f"IslandPopup.qml {mod} visibility expression changed")
    if "Layout.fillWidth: true" not in block:
        failures.append(f"IslandPopup.qml {mod} missing Layout.fillWidth: true")
    for forbidden in forbidden_in_popup_modules:
        if forbidden in block:
            failures.append(f"IslandPopup.qml {mod} must not reference {forbidden}")

# qa-cycles must remain strictly opt-in (no startup shell probe on normal runs)
# and must include AppletPopup frame padding when driving hostWindow size.
if "property bool qaResizeEnabled: false" not in qa_text:
    failures.append("qa-cycles must default qaResizeEnabled to false")
if "execEngine.connectSource" in qa_text or "qaResizeEnvCmd" in qa_text:
    failures.append("qa-cycles must not spawn a shell via execEngine on normal CYCLES runs")
for req in (
    "const padW = Math.max(0, Math.round(fr.aiWindowPadWidth || 0))",
    "const padH = Math.max(0, Math.round(fr.aiWindowPadHeight || 0))",
    "win.width = targetBodyW + padW",
    "win.height = targetBodyH + padH",
):
    if req not in qa_text:
        failures.append(f"qa-cycles missing popup window padding adjustment: {req}")

check_balanced(text, "IslandMorphWindow.qml")
check_balanced(popup_text, "IslandPopup.qml")
check_balanced(main_text, "main.qml")

if failures:
    for f in failures:
        print(f"FAIL: {f}", file=sys.stderr)
    sys.exit(1)

print("PASS: IslandMorphWindow.qml, IslandPopup.qml, and main.qml structural geometry check")
