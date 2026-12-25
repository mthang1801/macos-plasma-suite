#!/usr/bin/env bash
set -euo pipefail
umask 077
ulimit -c 0
[[ $EUID == 1000 && $0 == /run/island/session.sh && $(systemd-detect-virt --vm) == kvm ]]
grep -qw 'island.interactive=1' /proc/cmdline
grep -qw 'root=LABEL=ISLAND43' /proc/cmdline
stage() { echo "ISLAND_TRIAL $1" >/dev/ttyS0; }
trap 'stage "blocked=$LINENO"; echo "Sandbox stopped. Close the VM."' ERR
mkdir "$XDG_RUNTIME_DIR/island-trial"
stage desktop
if [[ -f /run/island/smoke ]]; then
    (journalctl --user -b -f -o cat -u plasma-plasmashell.service | grep --line-buffered -E "TRIAL_ERROR|TrialChat|macosglass.island" >/dev/ttyS0) &
fi
[[ $XDG_SESSION_TYPE == wayland && $(rpm -q --qf '%{VERSION}' plasma-workspace) == 6.7.6 ]]
echo 'Island AI  |  Fedora 43 KDE 6.7.6  |  Temporary session'
if grep -qw 'island.voice=1' /proc/cmdline; then
    # Voice clips only: no network, browser, CLI or panel.
    stage voice
    /run/island/probe voice >/dev/ttyS0
    exit 0
fi
# The scripted agent: no network, browser, CLI or consent.
scripted=0
if grep -qw 'island.demo=1' /proc/cmdline; then scripted=1; fi
if ((!scripted)); then
    nm-online -q -t 45
    curl -4fsS --connect-timeout 8 --max-time 15 --retry 2 https://accounts.google.com/robots.txt -o /dev/null
    stage google
fi

# A successful fork alone missed Firefox 143's Wayland startup crash.
# Check the parent and content process without reading command lines or pages.
open_browser() {
    local profile="$XDG_RUNTIME_DIR/island-browser" attempt parents forkserver
    mkdir "$profile"
    echo 'Starting Firefox. Keep Konsole open and use Alt+Tab to return here.'
    stage firefox-start
    /usr/bin/firefox --profile "$profile" "$1" </dev/null >/dev/null 2>&1 &
    browser_pid=$!
    for attempt in {1..35}; do
        sleep 1
        if ! kill -0 "$browser_pid" 2>/dev/null; then
            stage firefox-exited
            return 1
        fi
        (( attempt >= 12 )) || continue
        # Firefox 161 normally creates web processes through a forkserver.
        parents=$browser_pid
        if forkserver=$(pgrep -o -P "$browser_pid" -x forkserver); then
            parents+=",$forkserver"
        fi
        if pgrep -P "$parents" -x 'Web Content|Isolated Web Co|WebIsolated' >/dev/null; then
            stage firefox
            return 0
        fi
    done
    stage firefox-timeout
    return 1
}

if [[ -f /run/island/smoke ]]; then
    open_browser https://accounts.google.com/robots.txt
    kill -TERM "$browser_pid"
    wait "$browser_pid" || :
fi
media_mode=0
if grep -qw 'island.media=1' /proc/cmdline; then
    media_mode=1
fi
if ((scripted)) && [[ -f /run/island/history ]]; then
    # Follows plasmashell from before its first word and across its restart.
    (journalctl -b -f -o cat --user-unit=plasma-plasmashell.service | /run/island/probe history-run >/dev/ttyS0) &
fi
if (( ! media_mode )); then
    plugin="$HOME/.local/share/plasma/plasmoids/com.macosglass.island"
    mkdir -p "$(dirname "$plugin")"
    cp -r /run/island/plasmoids/island "$plugin"
    sleep 4
    busctl --timeout=60s --user call org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell evaluateScript s '
const panel = new Panel("org.kde.panel");
panel.location = "top";
panel.height = 36;
panel.addWidget("org.kde.plasma.panelspacer");
panel.addWidget("com.macosglass.island");
panel.addWidget("org.kde.plasma.panelspacer");'
    stage panel
    if [[ -d /run/island/samples ]]; then
        # Files to attach, and a microphone that repeats the spoken sample.
        # qemu has no audio device, so nothing from the host can be heard.
        mkdir "$HOME/Mau"
        cp /run/island/samples/sample.{png,pdf} "$HOME/Mau/"
        echo 'Mã ghi chú: KIWI 58' >"$HOME/Mau/ghi-chu.txt"
        pw-loopback --channels 1 \
            --capture-props 'media.class=Audio/Sink node.name=island_in' \
            --playback-props 'media.class=Audio/Source node.name=island_mic' </dev/null >/dev/null 2>&1 &
        (while sleep 2; do pw-play --target island_in /run/island/samples/sample.wav || :; done) </dev/null >/dev/null 2>&1 &
        stage samples
    fi
fi
if ((scripted)); then
    echo "Trợ lý viết sẵn để thử: không CLI, không tài khoản, không mạng. Gõ có chữ \"dài\" để nhận câu trả lời dài."
else
    echo "Internet OK via virtual Ethernet. Ctrl+click the CLI link to open Firefox."
    echo "Copy from Konsole: Ctrl+Shift+C. Paste here: Ctrl+Shift+V."
fi
if (( media_mode )) && [[ ! -e /run/island/smoke ]]; then
    echo "Chỉ dùng tài khoản cá nhân để thử nghiệm. Đảm bảo đã TẮT trả phí vượt hạn mức (paid credit overages)."
    used=$(grep -oE 'island[.]used=[0-2]\b' /proc/cmdline)
    echo "Trước tiên hỏi hạn mức bằng /usage, không gọi mô hình. Sau khi bạn đồng ý, tối đa $((3-${used#*=})) lượt thử bằng mẫu tự tạo (ảnh PNG, âm thanh WAV, PDF) sẽ được gửi. Không cần bảng điều khiển Plasma ở chế độ này."
    echo "Nhập 1 + Enter để xác nhận đã tắt trả phí vượt hạn mức, hoặc 0 để thoát."
    stage consent
    while read -r choice; do
        case "$choice" in
            1) break ;;
            0) exit 0 ;;
            *) echo '1 để xác nhận, 0 để thoát' ;;
        esac
    done
    [[ ${choice:-} == 1 ]] || exit 1
    open_browser https://accounts.google.com/
elif [[ ! -e /run/island/smoke ]] && ((!scripted)); then
    echo "Personal TEST account only. Verify paid credit overages are OFF."
    used=$(grep -oE 'island[.]used=[0-4]\b' /proc/cmdline)
    used=${used#*=}
    [[ $used =~ ^[0-4]$ ]]
    echo "$((5-used)) manual prompts remaining. Test files only, no tools or MCP. Signing out ends the session."
    echo "Type 1 + Enter to confirm overages OFF, or 0 to exit."
    stage consent
    while read -r choice; do
        case "$choice" in
            1) break ;;
            0) exit 0 ;;
            *) echo '1 to confirm, 0 to cancel' ;;
        esac
    done
    [[ ${choice:-} == 1 ]] || exit 1
    open_browser https://accounts.google.com/
fi
original=$(stty -g)
trap 'stty "$original"' EXIT
# The broker stays when the CLI session ends, so say so and give the terminal back.
follow() {
    local line
    while read -r line; do
        [[ $line == 'ISLAND_TRIAL worker-ended' ]] || continue
        # A failure here must not end the reader: tee would die with it.
        stty "$original" </dev/tty || :
        echo 'The CLI session has ended. History stays readable in the panel until you sign out there or close this window.' >/dev/tty || :
    done
}
systemd-run --user --quiet --scope -p CPUQuota=50% -p MemoryHigh=640M -p MemoryMax=1G -p TasksMax=256 \
    /run/island/probe interactive 0<>/dev/tty > >(tee /dev/ttyS0 >(follow))
stage end
echo "Local session ended. Close the VM to discard Firefox and the temporary desktop."
