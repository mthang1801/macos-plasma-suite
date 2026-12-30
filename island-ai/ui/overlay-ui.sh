#!/usr/bin/env bash
# overlay-ui.sh UI_FOLDER: the patches that put the AI tab into a copy of the Island.
# The Island that ships to users is never patched.
# Either every patch applies, or no file of the folder is changed.
set -euo pipefail

[[ $# == 1 && -d $1 ]] || { echo "usage: $0 UI_FOLDER" >&2; exit 2; }
ui=$1
files=(main.qml IslandPopup.qml IslandMorphWindow.qml)

# Patched copies, inside the folder so that moving them into place is a rename.
work=$(mktemp -d "$ui/.overlay.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
for file in "${files[@]}"; do
    cp -p -- "$ui/$file" "$work/"
done

fail() {
    echo "$1" >&2
    exit 1
}
# $1 file, $2 text only the patch puts there, $3 name of the patch
absent() {
    ! grep -Fq -- "$2" "$work/$1" || fail "failed to patch $3 in $ui/$1: already patched"
}
# $1 file, $2 anchor as a pattern for grep, $3 name of the patch
once() {
    local n
    n=$(grep -c -- "$2" "$work/$1" || :)
    [[ $n != 0 ]] || fail "failed to patch $3 in $ui/$1: the anchor is not there"
    [[ $n == 1 ]] || fail "failed to patch $3 in $ui/$1: the anchor is there $n times"
}
# sed says nothing when it does nothing, so every patch is looked for afterwards.
need() {
    grep -Fq -- "$2" "$work/$1" || fail "failed to patch $3 in $ui/$1"
}

enabled='if (tabId === "ai") return true;'
absent main.qml "$enabled" isTabEnabled
once main.qml 'function isTabEnabled(tabId) {' isTabEnabled
sed -i '/function isTabEnabled(tabId) {/a\        if (tabId === "ai") return true;' "$work/main.qml"
need main.qml "$enabled" isTabEnabled

# "Mở" of the helper's notification opens the Island at the AI tab.
opener='    AiOpener { id: aiOpener; shown: root.activeTab === "ai" && (morphOverlay.isExpanded || (root.inPanel ? root.expanded : root.previewPopupOpen)); onOpenRequested: root.openTab("ai") }'
absent main.qml 'AiOpener {' AiOpener
once main.qml '^    IslandMorphWindow {$' AiOpener
sed -i "/^    IslandMorphWindow {$/i\\$opener" "$work/main.qml"
need main.qml "$opener" AiOpener

# Wire AI busy state into both panel and preview compact pills.
panel_busy='        aiBusy: aiOpener.busy'
preview_busy='                            aiBusy: aiOpener.busy'
! grep -Fxq -- "$panel_busy" "$work/main.qml" || fail "failed to patch compact aiBusy in $ui/main.qml: already patched"
! grep -Fxq -- "$preview_busy" "$work/main.qml" || fail "failed to patch preview aiBusy in $ui/main.qml: already patched"
once main.qml '^    compactRepresentation: IslandCompact {$' 'compact aiBusy'
once main.qml '^                        IslandCompact {$' 'preview aiBusy'
sed -i '/^    compactRepresentation: IslandCompact {$/a\        aiBusy: aiOpener.busy' "$work/main.qml"
sed -i '/^                        IslandCompact {$/a\                            aiBusy: aiOpener.busy' "$work/main.qml"
grep -Fxq -- "$panel_busy" "$work/main.qml" || fail "failed to patch compact aiBusy in $ui/main.qml"
grep -Fxq -- "$preview_busy" "$work/main.qml" || fail "failed to patch preview aiBusy in $ui/main.qml"

for item in IslandPopup IslandMorphWindow; do
    scope=popupRoot
    if [[ $item == IslandMorphWindow ]]; then scope=morphWin; fi
    name="$item.qml"
    file="$work/$name"

    absent "$name" 'tabs.push({id:"ai",' 'the tab list'
    once "$name" 'return tabs;' 'the tab list'
    sed -i '/return tabs;/i\        tabs.push({id:"ai",label:"AI",icon:"tools-wizard-symbolic"});' "$file"
    need "$name" 'tabs.push({id:"ai",' 'the tab list'

    absent "$name" 'visible: tabBtn.isSelected || tabBtn.modelData.id === "ai"' 'the tab label'
    once "$name" 'text: tabBtn\.modelData\.label' 'the tab label'
    sed -i '/text: tabBtn.modelData.label/a\                                        visible: tabBtn.isSelected || tabBtn.modelData.id === "ai"' "$file"
    need "$name" 'visible: tabBtn.isSelected || tabBtn.modelData.id === "ai"' 'the tab label'

    absent "$name" 'id: aiTrialLoader' aiTrialLoader
    once "$name" 'DropShelfModule {' aiTrialLoader
    sed -i "/DropShelfModule {/i\\                    AiChatLoader { id: aiTrialLoader; objectName: \"aiTrialLoader\"; Layout.fillWidth: true; active: $scope.resolvedTab === \"ai\"; visible: active; source: \"TrialChat.qml\" }" "$file"
    need "$name" 'AiChatLoader { id: aiTrialLoader; objectName: "aiTrialLoader";' aiTrialLoader

    absent "$name" 'aiTrialLoader.item.fileDialogOpen' fileDialogOpen
    once "$name" 'readonly property bool fileDialogOpen: shelfModule\.fileDialogOpen' fileDialogOpen
    sed -i 's/readonly property bool fileDialogOpen: shelfModule\.fileDialogOpen/readonly property bool fileDialogOpen: shelfModule.fileDialogOpen || (aiTrialLoader.item !== null \&\& aiTrialLoader.item.fileDialogOpen === true)/' "$file"
    need "$name" 'readonly property bool fileDialogOpen: shelfModule.fileDialogOpen || (aiTrialLoader.item !== null && aiTrialLoader.item.fileDialogOpen === true)' fileDialogOpen

    absent "$name" 'AiTabPill' 'the AI pill'
    once "$name" '^ *id: tabBtn$' 'the AI pill'
    sed -i '/^ *id: tabBtn$/a\                        Loader { z: 1; anchors.fill: parent; active: tabBtn.isSelected \&\& tabBtn.modelData.id === "ai"; sourceComponent: Component { AiTabPill { dark: Glass.GlassTokens.isDark; hovered: tabBtn.isHovered } } }' "$file"
    need "$name" 'AiTabPill {' 'the AI pill'
done

# An overlay would cover the file dialog. Step behind it until the Island gets the
# keyboard back. "active" stays true while a dialog of this window has it.
behind='    LayerShell.Window.layer: morphWin.fileDialogOpen && morphWin.activeFocusItem === null ? LayerShell.Window.LayerBottom : LayerShell.Window.LayerOverlay'
name=IslandMorphWindow.qml
absent "$name" 'activeFocusItem === null ? LayerShell.Window.LayerBottom' 'the layer rule'
once "$name" '^    LayerShell\.Window\.layer: LayerShell\.Window\.LayerOverlay$' 'the layer rule'
sed -i 's/^    LayerShell\.Window\.layer: LayerShell\.Window\.LayerOverlay$/    LayerShell.Window.layer: morphWin.fileDialogOpen \&\& morphWin.activeFocusItem === null ? LayerShell.Window.LayerBottom : LayerShell.Window.LayerOverlay/' "$work/$name"
need "$name" "$behind" 'the layer rule'

for file in "${files[@]}"; do
    mv -- "$work/$file" "$ui/$file"
done
