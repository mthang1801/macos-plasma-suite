#!/usr/bin/env python3
"""Structural regression check for IslandMorphWindow.qml geometry expressions."""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[5]
MORPH = ROOT / "plasmoids/island/contents/ui/IslandMorphWindow.qml"
POPUP = ROOT / "plasmoids/island/contents/ui/IslandPopup.qml"
MAIN = ROOT / "plasmoids/island/contents/ui/main.qml"
CONFIG_XML = ROOT / "plasmoids/island/contents/config/main.xml"
RESIZE_MODEL = ROOT / "plasmoids/island/contents/ui/AiResizeModel.qml"
RESIZE_HANDLES = ROOT / "plasmoids/island/contents/ui/AiResizeHandles.qml"
TOKENS = ROOT / "plasmoids/island/contents/ui/shared/GlassTokens.qml"
if not TOKENS.exists():
    TOKENS = ROOT / "shared/GlassTokens.qml"
QA_CYCLES = ROOT / "island-ai/tests/agyvm/kde/cycles/qa-cycles"
text = MORPH.read_text(encoding="utf-8")
popup_text = POPUP.read_text(encoding="utf-8")
main_text = MAIN.read_text(encoding="utf-8")
config_text = CONFIG_XML.read_text(encoding="utf-8")
model_text = RESIZE_MODEL.read_text(encoding="utf-8")
handles_text = RESIZE_HANDLES.read_text(encoding="utf-8")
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
    'readonly property alias aiResizeModel: aiResizeModel',
    'readonly property int bodyWidth: Math.round(islandBody.width)',
    'readonly property int bodyHeight: Math.round(islandBody.height)',
    'readonly property bool popupSettled: morphWin.visible && morphWin.isExpanded && morphWin.morphSettled',
    'readonly property bool aiTabActive: resolvedTab === "ai"',
    'readonly property int clampedPopupWidth: Math.max(300, Math.min(440, popupWidth))',
    'readonly property int naturalExpandedWidth: clampedPopupWidth + (Glass.GlassTokens.paddingMenu * 2) + 8',
    'readonly property int naturalExpandedHeight: Math.max(156, Math.round(contentCol.implicitHeight) + 28)',
    'readonly property int clampedExpandedWidth: Math.round(aiResizeModel.effectiveWidth)',
    'readonly property int shadowPad: 16',
    'readonly property int targetExpandedHeight: Math.round(aiResizeModel.effectiveHeight)',
    'readonly property int targetWindowWidth: clampedExpandedWidth + (shadowPad * 2)',
    'readonly property int targetWindowHeight: Math.max(400, targetExpandedHeight + (shadowPad * 2))',
    'property int savedBodyWidth: -1',
    'property int savedBodyHeight: -1',
    'signal bodySizeCommitted(int bodyWidth, int bodyHeight)',
    'property rect availableScreenRect: Qt.rect(0, 0, 0, 0)',
    'desktopAvailableWidth',
    'desktopAvailableHeight',
    'enabled: morphWin.animEnabled && !aiResizeModel.dragging',
    'AiResizeHandles {',
    'active: morphWin.popupSettled',
    'windowOriginX: morphWin.anchorLeftX',
    'width: morphWin.isExpanded ? morphWin.clampedExpandedWidth : morphWin.collapsedWidth',
    'height: morphWin.isExpanded ? morphWin.targetExpandedHeight : morphWin.collapsedHeight',
    'radius: morphWin.isExpanded ? 24 : (morphWin.collapsedHeight / 2)',
    'anchors.horizontalCenterOffset: morphWin.isExpanded ? 0 : morphWin.collapsedCenterOffsetX',
    'found.Layout.fillHeight = morphWin.aiTabActive;',
]
for line in required_morph:
    if line not in text:
        failures.append(f"missing in IslandMorphWindow.qml: {line}")

# Shared Monolithic Morph resize must not gate sizing or handles to AI-only.
if "aiResizable" in text:
    failures.append("IslandMorphWindow.qml must not gate resize behavior on aiResizable (all tabs are resizable)")
if "aiResizeModel.reset()" in text:
    failures.append("IslandMorphWindow.qml must not reset aiResizeModel (never overwrite user preference on screen change)")

# Declarative window width/height must bind to coalesced _windowWidth/_windowHeight (fallback to targetWindowWidth/Height).
if not re.search(r"^\s*readonly property int _windowWidth:\s*_committedWindowWidth\s*>\s*0\s*\?\s*_committedWindowWidth\s*:\s*targetWindowWidth\s*$", text, re.MULTILINE):
    failures.append("IslandMorphWindow.qml missing declarative _windowWidth fallback to targetWindowWidth")
if not re.search(r"^\s*readonly property int _windowHeight:\s*_committedWindowHeight\s*>\s*0\s*\?\s*_committedWindowHeight\s*:\s*targetWindowHeight\s*$", text, re.MULTILINE):
    failures.append("IslandMorphWindow.qml missing declarative _windowHeight fallback to targetWindowHeight")
if not re.search(r"^\s*width:\s*_windowWidth\s*$", text, re.MULTILINE):
    failures.append("Window width must be declaratively bound to _windowWidth")
if not re.search(r"^\s*height:\s*_windowHeight\s*$", text, re.MULTILINE):
    failures.append("Window height must be declaratively bound to _windowHeight")

# Must not imperatively overwrite morphWin.width / morphWin.height (which breaks declarative bindings).
if re.search(r"\bmorphWin\.(?:width|height)\s*=", text):
    failures.append("imperative assignment to morphWin.width/height breaks declarative bindings")

# Per-frame coalesced commit on GUI thread + flush on hide + clean end on collapse/tab switch.
if not re.search(r"\bonAfterAnimating\s*:", text):
    failures.append("missing GUI-thread per-frame commit handler onAfterAnimating")

vis_block = extract_brace_block(text, r"\bonVisibleChanged\s*:")
if not vis_block or "_sizeCommitPending" not in vis_block or "applyPendingWindowGeometry" not in vis_block or "aiResizeModel.end()" not in vis_block:
    failures.append("missing onVisibleChanged handler ending drag and flushing _sizeCommitPending when hidden")

collapse_block = extract_brace_block(text, r"\bfunction\s+collapse\s*\(")
if not collapse_block or "aiResizeModel.end()" not in collapse_block:
    failures.append("collapse() must finish active resize drag cleanly")

# scheduleWindowGeometryCommit and applyPendingWindowGeometry must cover ALL tabs (no AI-only early return).
sched_block = extract_brace_block(text, r"\bfunction\s+scheduleWindowGeometryCommit\s*\(")
if not sched_block or "morphWin.update()" not in sched_block:
    failures.append("scheduleWindowGeometryCommit missing per-frame update()")
elif re.search(r"if\s*\(\s*!(?:aiResizable|aiTabActive)\s*\)", sched_block):
    failures.append("scheduleWindowGeometryCommit must run for all tabs, not AI-only")

apply_block = extract_brace_block(text, r"\bfunction\s+applyPendingWindowGeometry\s*\(")
if not apply_block or "computeAnchorLeftX" not in apply_block:
    failures.append("applyPendingWindowGeometry missing centered anchor calculation")
else:
    if re.search(r"if\s*\(\s*!(?:aiResizable|aiTabActive)\s*\)", apply_block):
        failures.append("applyPendingWindowGeometry must run for all tabs, not AI-only")
    if "nextW !== prevW" not in apply_block:
        failures.append("applyPendingWindowGeometry must only re-anchor horizontally when width changes (no height-only position jump)")

# onScreenChanged must preserve user preference while re-fitting geometry.
screen_block = extract_brace_block(text, r"\bonScreenChanged\s*:")
if not screen_block or "applyPendingWindowGeometry()" not in screen_block:
    failures.append("onScreenChanged must re-apply geometry for the new screen")
elif "aiResizeModel.reset()" in screen_block:
    failures.append("onScreenChanged must not reset aiResizeModel preference")

# Handles must never be active during open/close morph (requires popupSettled, not bare isExpanded).
if re.search(r"active:\s*[^;\n]*isExpanded\s*&&\s*morphWin\.visible", text):
    failures.append("AiResizeHandles.active uses isExpanded && visible instead of popupSettled (active during open morph)")

# Persistence: config/main.xml per-applet Int keys (default -1) and main.qml write-only-when-changed wiring.
for key in ("expandedWidth", "expandedHeight"):
    if not re.search(
        rf'<entry\s+name="{key}"\s+type="Int">\s*<label>[^<]+</label>\s*<default>-1</default>\s*</entry>',
        config_text,
        re.DOTALL,
    ):
        failures.append(f"config/main.xml missing Int entry {key} with default -1")
if '<entry name="popupWidth" type="Int">' not in config_text:
    failures.append("config/main.xml missing preserved popupWidth entry")

# main.qml must bind availableScreenRect + savedBodyWidth/Height and write only when changed.
morph_inst = extract_brace_block(main_text, r"\bIslandMorphWindow\s*\{")
if not morph_inst:
    failures.append("missing IslandMorphWindow instance in main.qml")
else:
    for req in (
        "availableScreenRect: root.availableScreenRect",
        "popupWidth: Plasmoid.configuration.popupWidth",
        "savedBodyWidth: Plasmoid.configuration.expandedWidth",
        "savedBodyHeight: Plasmoid.configuration.expandedHeight",
        "onBodySizeCommitted:",
        "if (Plasmoid.configuration.expandedWidth !== nextWidth)",
        "if (Plasmoid.configuration.expandedHeight !== nextHeight)",
    ):
        if req not in morph_inst:
            failures.append(f"main.qml IslandMorphWindow missing: {req}")

# Preserve overlay-ui.sh and prep-variant anchors in main.qml and IslandMorphWindow.qml.
if '    IslandMorphWindow {\n        id: morphOverlay\n\n        mediaCtrl: mediaController\n' not in main_text:
    failures.append("main.qml broke prep-variant morphOverlay anchor")
if "function isTabEnabled(tabId) {" not in main_text:
    failures.append("main.qml missing overlay-ui.sh isTabEnabled anchor")
for anchor, expected_count in (
    ("return tabs;", 1),
    ("text: tabBtn.modelData.label", 1),
    ("DropShelfModule {", 1),
    ("readonly property bool fileDialogOpen: shelfModule.fileDialogOpen", 1),
    ("    LayerShell.Window.layer: LayerShell.Window.LayerOverlay", 1),
):
    if text.count(anchor) != expected_count:
        failures.append(f"IslandMorphWindow.qml overlay-ui.sh anchor count mismatch for {anchor!r}")
if '                        visible: morphWin.enableTimer && morphWin.resolvedTab === "timer"\n' not in text:
    failures.append("IslandMorphWindow.qml broke prep-variant TimerModule visibility anchor")

# AiResizeModel.qml must emit dragCompleted and remember both axes on single-edge drag.
for req in (
    "signal dragCompleted(int width, int height)",
    "if (userHeight < 0)",
    "if (userWidth < 0)",
    "dragCompleted(",
):
    if req not in model_text:
        failures.append(f"AiResizeModel.qml missing: {req}")

# AiResizeHandles.qml must track centroid changes too so dragging back to press point updates.
for req in (
    "onCentroidChanged:",
    "onTranslationChanged:",
):
    if req not in handles_text:
        failures.append(f"AiResizeHandles.qml missing: {req}")

# Verify contentWrapper keeps fixed expanded dimensions.
cw_block = extract_brace_block(text, r"\bItem\s*\{\s*\n\s*id:\s*contentWrapper\b")
if not cw_block:
    failures.append("missing contentWrapper block")
else:
    for req in ("width: morphWin.clampedExpandedWidth", "height: morphWin.targetExpandedHeight"):
        if req not in cw_block:
            failures.append(f"contentWrapper missing: {req}")

# Verify contentCol keeps production margins, spacing, AI-only fill height, and non-AI implicitHeight fallback.
cc_block = extract_brace_block(text, r"\bColumnLayout\s*\{\s*\n\s*id:\s*contentCol\b")
if not cc_block:
    failures.append("missing contentCol block")
else:
    for req in (
        "anchors.leftMargin: 12",
        "anchors.rightMargin: 12",
        "anchors.topMargin: 6",
        "spacing: 8",
        "morphWin.aiTabActive && morphWin._aiLoaderItem !== null",
        ": contentCol.implicitHeight",
    ):
        if req not in cc_block:
            failures.append(f"contentCol missing: {req}")

# Verify openFromAnchor centers via computeAnchorLeftX and flushes initial window geometry.
open_block = extract_brace_block(text, r"\bfunction\s+openFromAnchor\s*\(")
if not open_block:
    failures.append("missing openFromAnchor function")
else:
    for req in (
        "anchorLeftX = computeAnchorLeftX(morphWin.targetWindowWidth);",
        "applyPendingWindowGeometry();",
    ):
        if req not in open_block:
            failures.append(f"openFromAnchor missing: {req}")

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


# main.qml fullRepresentation all-tab Classic Detached + expanded preview resize guards.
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
        'Layout.preferredWidth: preferredBodyWidth',
        'Layout.preferredHeight: preferredBodyHeight',
        'readonly property int aiPreviewChromeWidth: root.inPanel ? 0 : (previewMargin * 2)',
        'readonly property int aiPreviewChromeHeight: root.inPanel ? 0 : (previewStrip.implicitHeight + 10 + previewMargin * 2)',
        'readonly property var popupHostWindow: (root.inPanel && popupCardItem) ? popupCardItem.hostWindow : null',
        'readonly property int aiWindowPadWidth:',
        'readonly property int aiWindowPadHeight:',
        'readonly property bool popupResizable: !root.useMonolithicMorph',
        '(root.inPanel || root.previewPopupOpen)',
        'popupCardItem !== null',
        'AiResizeModel {',
        'id: popupAiResizeModel',
        'minWidth: Math.max(1, Math.round(fullRoot.bodyWidth))',
        'minHeight: Math.max(1, Math.round(fullRoot.bodyHeight))',
        'maxWidth: 600 + fullRoot.aiPreviewChromeWidth',
        'maxHeight: 800 + fullRoot.aiPreviewChromeHeight',
        'availableWidth: Math.max(0, fullRoot.aiAvailableWidth - fullRoot.aiWindowPadWidth)',
        'availableHeight: Math.max(0, fullRoot.aiAvailableHeight - fullRoot.aiWindowPadHeight)',
        'Plasmoid.configuration.expandedWidth',
        'Plasmoid.configuration.expandedHeight',
        'onUpperWidthChanged: if (fullRoot.popupResizable) fullRoot.syncLayoutBounds()',
        'onUpperHeightChanged: if (fullRoot.popupResizable) fullRoot.syncLayoutBounds()',
        'Layout.fillWidth: fullRoot.popupResizable',
        'Layout.fillHeight: fullRoot.popupResizable',
    ]
    for req in required_full:
        if req not in full_block:
            failures.append(f"missing in main.qml fullRepresentation: {req}")
    if "aiPopupActive" in full_block or 'resolvedTab === "ai"' in full_block:
        failures.append("main.qml fullRepresentation must enable popup resize on all expanded tabs, not AI-only")
    if "scheduleWindowSizeSync" in full_block:
        failures.append("main.qml fullRepresentation must not force window size sync back to minimum")
    if "aiChromeWidth" in full_block or "aiChromeHeight" in full_block:
        failures.append("main.qml must cap popup body at 600x800 (do not add paddingMenu*2 via aiChromeWidth/Height)")
    if re.search(r"Plasmoid\.configuration\.expanded(?:Width|Height)\s*=", full_block):
        failures.append("main.qml fullRepresentation must not overwrite R1 expandedWidth/expandedHeight (let Plasma persist popup size natively)")
    if '                    IslandPopup {\n                        visible: root.inPanel || root.previewPopupOpen\n\n                        mediaCtrl: mediaController\n' not in full_block:
        failures.append("main.qml broke prep-variant IslandPopup instantiation anchor")

    sync_block = extract_brace_block(full_block, r"\bfunction\s+syncLayoutBounds\s*\(")
    if not sync_block:
        failures.append("missing syncLayoutBounds in main.qml")
    else:
        for req in (
            "const maxW = popupResizable ? Math.max(minW, Math.round(popupAiResizeModel.upperWidth)) : minW;",
            "const maxH = popupResizable ? Math.max(minH, Math.round(popupAiResizeModel.upperHeight)) : minH;",
        ):
            if req not in sync_block:
                failures.append(f"main.qml syncLayoutBounds missing: {req}")
        if "scheduleWindowSizeSync" in sync_block:
            failures.append("main.qml syncLayoutBounds must not call scheduleWindowSizeSync")

# IslandPopup.qml all-tab horizontal fill, AI-only vertical fill, no forced window-size sync or timer.
required_popup = [
    'readonly property bool aiTabActive: resolvedTab === "ai"',
    'implicitWidth: mainCol.implicitWidth + (Glass.GlassTokens.paddingMenu * 2)',
    'implicitHeight: mainCol.implicitHeight + (Glass.GlassTokens.paddingMenu * 2)',
    'onChildrenChanged: popupRoot.syncAiLoaderLayout()',
    'found.Layout.fillHeight = popupRoot.aiTabActive;',
    'onAiTabActiveChanged: syncAiLoaderLayout()',
]
for req in required_popup:
    if req not in popup_text:
        failures.append(f"missing in IslandPopup.qml: {req}")

for forbidden in ("aiResizable", "windowSizeSyncTimer", "scheduleWindowSizeSync", "desiredWindowSize", "AiChatLoader", "TrialChat"):
    if forbidden in popup_text:
        failures.append(f"IslandPopup.qml must not contain {forbidden}")
if re.search(r"\b(?:hostWindow|w)\.(?:width|height)\s*=", popup_text):
    failures.append("IslandPopup.qml must not imperatively force hostWindow width/height")

# Preserve overlay-ui.sh and prep-variant anchors in IslandPopup.qml.
for anchor, expected_count in (
    ("return tabs;", 1),
    ("text: tabBtn.modelData.label", 1),
    ("DropShelfModule {", 1),
    ("readonly property bool fileDialogOpen: shelfModule.fileDialogOpen", 1),
    ("id: tabBtn", 1),
):
    if popup_text.count(anchor) != expected_count:
        failures.append(f"IslandPopup.qml overlay-ui.sh anchor count mismatch for {anchor!r}")
if '                visible: popupRoot.enableTimer && popupRoot.resolvedTab === "timer"\n' not in popup_text:
    failures.append("IslandPopup.qml broke prep-variant TimerModule visibility anchor")

popup_main_col = extract_brace_block(popup_text, r"\bColumnLayout\s*\{\s*\n\s*id:\s*mainCol\b")
if not popup_main_col:
    failures.append("missing mainCol block in IslandPopup.qml")
else:
    for req in (
        "anchors.left: parent.left",
        "anchors.top: parent.top",
        "anchors.margins: Glass.GlassTokens.paddingMenu",
        "width: Math.max(popupRoot.clampedPopupWidth, parent.width - (Glass.GlassTokens.paddingMenu * 2))",
        "popupRoot.aiTabActive && popupRoot._aiLoaderItem !== null",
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
check_balanced(model_text, "AiResizeModel.qml")
check_balanced(handles_text, "AiResizeHandles.qml")

if failures:
    for f in failures:
        print(f"FAIL: {f}", file=sys.stderr)
    sys.exit(1)

print("PASS: IslandMorphWindow.qml, IslandPopup.qml, and main.qml structural geometry check")
