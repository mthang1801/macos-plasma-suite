#!/usr/bin/env bash
# Only the guest gets this test plugin and the Telex tables.
set -euo pipefail
here=$(cd -- "$(dirname -- "$0")" && pwd)
qt=${ISLAND_TEST_QT_ROOT:-/usr}
inc=$qt/include/qt6
out=$1/modules/Island/Chat
mkdir -p "$out"
rpm -V m17n-lib m17n-db
cp -L /usr/lib64/libm17n{,-core}.so.0 "$out/"
cp -r /usr/share/m17n "$1/"
"$qt/lib64/qt6/libexec/moc" -I"$inc" "$here/instrument/chat.cpp" -o "$out/chat.moc"
# shellcheck disable=SC2016 # The dynamic loader resolves $ORIGIN in the guest.
g++ -std=c++20 -fPIC -O2 -Wall -Wextra -shared -Wl,-z,defs -Wl,-rpath,'$ORIGIN' \
    -I"$out" -isystem "$qt/include" -isystem "$inc" -isystem "$inc/QtCore" \
    -isystem "$inc/QtQml" -isystem "$inc/QtGui" -isystem "$inc/QtQuick" \
    "$here/instrument/chat.cpp" -o "$out/libchatprobe.so" \
    -l:libQt6Quick.so.6 -l:libQt6Qml.so.6 -l:libQt6Gui.so.6 -l:libQt6Core.so.6 \
    -l:libm17n.so.0 -l:libm17n-core.so.0
rm "$out/chat.moc"
printf 'module Island.Chat\nplugin chatprobe\n' > "$out/qmldir"
