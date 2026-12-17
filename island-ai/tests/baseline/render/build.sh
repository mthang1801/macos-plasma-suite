#!/usr/bin/env bash
# Build into a private guest staging tree. An extracted Qt SDK is sufficient.
set -euo pipefail
here=$(cd -- "$(dirname -- "$0")" && pwd)
qt=${ISLAND_TEST_QT_ROOT:-/usr}
inc=$qt/include/qt6
out=$1/Island/Probe
mkdir -p "$out"
"$qt/lib64/qt6/libexec/moc" -I"$inc" "$here/probe.cpp" -o "$out/probe.moc"
g++ -std=c++20 -fPIC -O2 -Wall -Wextra -shared -Wl,-z,defs -I"$out" -isystem "$inc" \
    -isystem "$inc/QtCore" -isystem "$inc/QtQml" -isystem "$inc/QtGui" -isystem "$inc/QtQuick" \
    "$here/probe.cpp" -o "$out/libislandprobe.so" \
    -l:libQt6Quick.so.6 -l:libQt6Qml.so.6 -l:libQt6Gui.so.6 -l:libQt6Core.so.6
rm "$out/probe.moc"
printf 'module Island.Probe\nplugin islandprobe\n' > "$out/qmldir"
