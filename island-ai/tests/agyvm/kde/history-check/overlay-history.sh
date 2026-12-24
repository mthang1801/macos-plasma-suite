#!/usr/bin/env bash
# overlay-history.sh UI_FOLDER: puts the driver of the history run into the copy
# of the tab in a trial VM. The sources are not changed.
set -euo pipefail
[[ $# == 1 && -f $1/TrialChat.qml ]] || { echo "usage: $0 UI_FOLDER" >&2; exit 2; }
ui=$1
anchor='    readonly property bool smoke: false'
[[ $(grep -cxF -- "$anchor" "$ui/TrialChat.qml") == 1 ]] || { echo "no single anchor in $ui/TrialChat.qml" >&2; exit 1; }
cp -- "$(dirname "$0")/AiHistoryDrive.qml" "$ui/"
sed -i "/^$anchor\$/a\\    AiHistoryDrive { tab: chat; transcript: panel; input: composer; downloads: exporter }" "$ui/TrialChat.qml"
grep -qF 'AiHistoryDrive { tab: chat;' "$ui/TrialChat.qml"
