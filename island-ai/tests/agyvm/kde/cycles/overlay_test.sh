#!/usr/bin/env bash
# Runs overlay-ui.sh on copies of the Island: once as it is, and once for every
# anchor taken away, which must stop it with a message.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
overlay="$here/../../../../ui/overlay-ui.sh"
island="$here/../../../../../plasmoids/island/contents/ui"
work=$(mktemp -d "${TMPDIR:-/tmp}/overlay-test.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT

failures=0
fail() {
    echo "FAIL $*" >&2
    failures=$((failures + 1))
}

fresh() {
    mkdir "$work/$1"
    cp -- "$island"/{main.qml,IslandPopup.qml,IslandMorphWindow.qml} "$work/$1/"
}

fresh whole
if ! "$overlay" "$work/whole"; then
    fail "the patches do not apply to the Island of this tree"
fi
for item in IslandPopup IslandMorphWindow; do
    scope=popupRoot
    if [[ $item == IslandMorphWindow ]]; then scope=morphWin; fi
    file="$work/whole/$item.qml"
    [[ $(grep -c 'AiTabPill {' "$file") == 1 ]] || fail "$item: no single AiTabPill"
    # The pill belongs to the tab button and is made for the selected AI tab only.
    grep -A1 '^ *id: tabBtn$' "$file" | grep -Fq 'Loader { z: 1; anchors.fill: parent; active: tabBtn.isSelected && tabBtn.modelData.id === "ai"; sourceComponent: Component { AiTabPill { dark: Glass.GlassTokens.isDark; hovered: tabBtn.isHovered } } }' \
        || fail "$item: the pill is not in the tab button"
    # The AI tab uses the async loading component, activates only on the AI tab, and never creates TrialChat eagerly.
    ! grep -Eq '(^|[^A-Za-z0-9_])Loader \{ id: aiTrialLoader;' "$file" || fail "$item: still uses plain synchronous Loader for aiTrialLoader"
    [[ $(grep -c 'AiChatLoader {' "$file") == 1 ]] || fail "$item: no single AiChatLoader"
    grep -B1 'DropShelfModule {' "$file" | grep -Fq "                    AiChatLoader { id: aiTrialLoader; objectName: \"aiTrialLoader\"; Layout.fillWidth: true; active: $scope.resolvedTab === \"ai\"; visible: active; source: \"TrialChat.qml\" }" \
        || fail "$item: aiTrialLoader does not integrate async AiChatLoader gated on resolvedTab === \"ai\""
    ! grep -Fq 'TrialChat {' "$file" || fail "$item: eager TrialChat instantiation"
    grep -Fq 'readonly property bool fileDialogOpen: shelfModule.fileDialogOpen || (aiTrialLoader.item !== null && aiTrialLoader.item.fileDialogOpen === true)' "$file" \
        || fail "$item: fileDialogOpen does not guard aiTrialLoader.item"
done
! grep -Fq 'TrialChat {' "$work/whole/main.qml" || fail "main.qml: eager TrialChat instantiation"

# Plain IslandCompact ships without optional AI and must not require QtQuick.Shapes.
[[ -f "$island/IslandCompact.qml" ]] || fail "IslandCompact.qml: missing from plain Island"
! grep -Eq '^[[:space:]]*import[[:space:]]+QtQuick\.Shapes([[:space:];]|$)' "$island/IslandCompact.qml" \
    || fail "IslandCompact.qml: plain Island must not import QtQuick.Shapes"

# "Mở" of the helper's notification: one opener beside the morph window, also driving compact aiBusy.
[[ $(grep -c 'AiOpener {' "$work/whole/main.qml") == 1 ]] || fail "main.qml: no single AiOpener"
grep -Fxq '    AiOpener { id: aiOpener; shown: root.activeTab === "ai" && (morphOverlay.isExpanded || (root.inPanel ? root.expanded : root.previewPopupOpen)); onOpenRequested: root.openTab("ai") }' \
    "$work/whole/main.qml" || fail "main.qml: the opener does not expose aiOpener and open the AI tab"

# Wire aiBusy: aiOpener.busy once inside each IslandCompact (panel and preview).
[[ $(grep -c 'aiBusy: aiOpener\.busy' "$work/whole/main.qml") == 2 ]] \
    || fail "main.qml: expected aiBusy: aiOpener.busy twice (panel and preview IslandCompact)"
awk '
    function delta(line,    s, o, c) {
        s = line; o = gsub(/\{/, "{", s)
        s = line; c = gsub(/\}/, "}", s)
        return o - c
    }
    /^[[:space:]]*compactRepresentation:[[:space:]]*IslandCompact[[:space:]]*\{/ {
        in_panel = 1; panel_depth = delta($0)
        if ($0 ~ /aiBusy:[[:space:]]*aiOpener\.busy/) panel_hits++
        next
    }
    in_panel {
        if ($0 ~ /aiBusy:[[:space:]]*aiOpener\.busy/) panel_hits++
        panel_depth += delta($0)
        if (panel_depth <= 0) in_panel = 0
        next
    }
    /^[[:space:]]+IslandCompact[[:space:]]*\{/ {
        in_preview = 1; preview_depth = delta($0)
        if ($0 ~ /aiBusy:[[:space:]]*aiOpener\.busy/) preview_hits++
        next
    }
    in_preview {
        if ($0 ~ /aiBusy:[[:space:]]*aiOpener\.busy/) preview_hits++
        preview_depth += delta($0)
        if (preview_depth <= 0) in_preview = 0
        next
    }
    END { exit !(panel_hits == 1 && preview_hits == 1) }
' "$work/whole/main.qml" || fail "main.qml: aiBusy: aiOpener.busy must be wired once in each IslandCompact"

# Slice 2 integration wiring checks on patched main.qml (PlasmoidItem cannot load standalone).
qml_block() {
    awk -v pat="$1" '
        function delta(line,    s, o, c) {
            s = line; o = gsub(/\{/, "{", s)
            s = line; c = gsub(/\}/, "}", s)
            return o - c
        }
        !in_blk && $0 ~ pat { in_blk = 1; depth = 0 }
        in_blk {
            print
            depth += delta($0)
            if (depth <= 0) exit
        }
    ' "${2:--}"
}

visible_blk=$(qml_block '^[[:space:]]*function visibleTab[(]' "$work/whole/main.qml")
resolve_blk=$(qml_block '^[[:space:]]*function resolveTargetTab[(]' "$work/whole/main.qml")
toggle_blk=$(qml_block '^[[:space:]]*function toggleOrOpenTab[(]' "$work/whole/main.qml")
expanded_blk=$(qml_block '^[[:space:]]*onExpandedChanged:' "$work/whole/main.qml")
preview_close_blk=$(qml_block '^[[:space:]]*onPreviewPopupOpenChanged:' "$work/whole/main.qml")
popup_item_blk=$(awk '/id: popupCardLoader/ { seen = 1 } seen { print }' "$work/whole/main.qml" | qml_block '^[[:space:]]*onItemChanged:')

# #1: AI-only config resolves and tracks "ai" via visibleTab/morphOverlay/popupCardRef without !root.inPanel gate.
[[ -n "$visible_blk" ]] && grep -Fq 'popupCardRef.resolvedTab' <<<"$visible_blk" \
    && grep -Fq 'morphOverlay.resolvedTab' <<<"$visible_blk" \
    && grep -Fq 'isTabEnabled(' <<<"$visible_blk" \
    && ! grep -Fq '!root.inPanel' <<<"$visible_blk" \
    || fail "main.qml: visibleTab() must resolve enabled popupCardRef/morphOverlay tab in all modes"
grep -Fq 'if (tabId && isTabEnabled(tabId))' <<<"$resolve_blk" \
    && grep -Fq 'visibleTab()' <<<"$resolve_blk" \
    && ! grep -Fq '!root.inPanel' <<<"$resolve_blk" \
    || fail "main.qml: resolveTargetTab() must keep explicit enabled tabId first and fall back to visibleTab() in panel and preview"

# #3 & #1: toggleOrOpenTab compares actual visibleTab() against resolved targetTab so disable-current and AI-only disabled-media toggle in one click.
! grep -Fq 'root.activeTab === tabId' <<<"$toggle_blk" \
    && grep -Fq 'visibleTab()' <<<"$toggle_blk" \
    && grep -Fq 'resolveTargetTab(tabId)' <<<"$toggle_blk" \
    || fail "main.qml: toggleOrOpenTab() must compare visibleTab() against resolveTargetTab(tabId) instead of root.activeTab === tabId"

# #4: Second keyboard activation closes open or pending morph and leaves explicit open untouched.
grep -Fq 'root._openingExplicitTab' <<<"$expanded_blk" \
    && grep -Fq 'morphOverlay.isExpanded' <<<"$expanded_blk" \
    && grep -Fq 'morphOverlay.pendingExpandOnFrame' <<<"$expanded_blk" \
    && grep -Fq 'morphOverlay.collapse()' <<<"$expanded_blk" \
    || fail "main.qml: onExpandedChanged must collapse open or pending morph while preserving _openingExplicitTab"

# Preview startup/close: do not pin startup lastUsedTab on popupCardLoader load; record visibleTab on close without overriding a later tab; keep previewPillLoader out of outer root.
! grep -Fq 'selectTab(' <<<"$popup_item_blk" \
    || fail "main.qml: popupCardLoader.onItemChanged must not pin startup lastUsedTab via selectTab()"
grep -Fq '!root.inPanel' <<<"$preview_close_blk" \
    && grep -Fq '!root.previewPopupOpen' <<<"$preview_close_blk" \
    && grep -Fq 'root.lastUsedTab === ""' <<<"$preview_close_blk" \
    && grep -Fq 'selectTab(visibleTab())' <<<"$preview_close_blk" \
    || fail "main.qml: onPreviewPopupOpenChanged must remember visibleTab() on preview close when lastUsedTab is still empty"
! awk '/^[[:space:]]*fullRepresentation:/ { exit } { print }' "$work/whole/main.qml" | grep -Fq 'previewPillLoader' \
    || fail "main.qml: outer root must not reference previewPillLoader (different component scope)"

# A layer surface over everything would hide the Island's own file dialog.
grep -Fxq '    LayerShell.Window.layer: morphWin.fileDialogOpen && morphWin.activeFocusItem === null ? LayerShell.Window.LayerBottom : LayerShell.Window.LayerOverlay' \
    "$work/whole/IslandMorphWindow.qml" || fail "IslandMorphWindow: the Island does not step behind its file dialog"

# The three files that are patched, as one checksum.
state() {
    cat -- "$work/$1"/{main.qml,IslandPopup.qml,IslandMorphWindow.qml} | sha256sum
}
# $1 folder, $2 what the message must hold, $3 what was done to the folder
stops() {
    local before message
    before=$(state "$1")
    if message=$("$overlay" "$work/$1" 2>&1); then
        fail "$3: the patches went through"
        return
    fi
    [[ $message == *"$2"* ]] || fail "$3: message was: ${message:-nothing}"
    [[ $(state "$1") == "$before" ]] || fail "$3: files were changed"
    [[ -z $(find "$work/$1" -mindepth 1 ! -name '*.qml') && $(find "$work/$1" -mindepth 1 | wc -l) == 3 ]] \
        || fail "$3: something was left in the folder"
}

stops whole 'already patched' 'a second run'

fresh half
sed -i 's/readonly property bool fileDialogOpen: shelfModule\.fileDialogOpen/& || (aiTrialLoader.item !== null \&\& aiTrialLoader.item.fileDialogOpen === true)/' "$work/half/IslandPopup.qml"
grep -Fq 'aiTrialLoader.item.fileDialogOpen' "$work/half/IslandPopup.qml" || fail "the test did not patch fileDialogOpen"
stops half "failed to patch fileDialogOpen in $work/half/IslandPopup.qml: already patched" 'fileDialogOpen patched before'

fresh twice
sed -i '/return tabs;/p' "$work/twice/IslandMorphWindow.qml"
stops twice "failed to patch the tab list in $work/twice/IslandMorphWindow.qml: the anchor is there 2 times" \
    'an anchor twice in the last file'

# file, anchor as it stands in the Island, name in the message
cases=(
    'main.qml|function isTabEnabled(tabId) {|isTabEnabled'
    'main.qml|IslandMorphWindow {|AiOpener'
    'main.qml|compactRepresentation: IslandCompact {|compact aiBusy'
    'main.qml|                        IslandCompact {|preview aiBusy'
    'IslandMorphWindow.qml|LayerShell.Window.layer: LayerShell.Window.LayerOverlay|the layer rule'
)
for item in IslandPopup IslandMorphWindow; do
    cases+=(
        "$item.qml|return tabs;|the tab list"
        "$item.qml|text: tabBtn.modelData.label|the tab label"
        "$item.qml|DropShelfModule {|aiTrialLoader"
        "$item.qml|readonly property bool fileDialogOpen: shelfModule.fileDialogOpen|fileDialogOpen"
        "$item.qml|id: tabBtn|the AI pill"
    )
done
n=0
for case in "${cases[@]}"; do
    IFS='|' read -r file anchor name <<<"$case"
    n=$((n + 1))
    fresh "case$n"
    target="$work/case$n/$file"
    grep -Fq -- "$anchor" "$target" || { fail "$file: the test's anchor '$anchor' is not there"; continue; }
    ANCHOR="$anchor" awk '{ i = index($0, ENVIRON["ANCHOR"]); if (i) $0 = substr($0, 1, i - 1) "gone" substr($0, i + length(ENVIRON["ANCHOR"])); print }' \
        "$target" > "$work/broken"
    mv -- "$work/broken" "$target"
    # Also for the last file: the ones before it stay as they were.
    stops "case$n" "failed to patch $name in $target" "$file without '$anchor'"
done

if ((failures)); then
    echo "overlay_test: $failures failure(s)" >&2
    exit 1
fi
echo "overlay_test: patches apply; a second run, a doubled anchor and $n missing anchors stop and change nothing"
