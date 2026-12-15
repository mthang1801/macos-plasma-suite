import QtQuick

Item {
    id: timerCtrl

    visible: false

    property bool running: false
    property bool completed: false
    property int totalSeconds: 0
    property int remainingSeconds: 0
    property bool isBreakMode: false
    property string sessionLabel: i18n("Focus")

    property bool sandboxMode: false
    property bool notifyOnFinish: true
    property int defaultPomodoroMinutes: 25
    property int defaultBreakMinutes: 5

    readonly property bool hasActiveTimer: running || remainingSeconds > 0 || completed
    readonly property real progressRatio: totalSeconds > 0
        ? Math.max(0.0, Math.min(1.0, 1.0 - (remainingSeconds / totalSeconds)))
        : 0.0
    readonly property string formattedRemaining: formatSeconds(
        hasActiveTimer ? remainingSeconds : Math.max(60, defaultPomodoroMinutes * 60)
    )

    signal runCommandRequested(string command)
    signal timerFinished(string label, bool wasBreak)

    function shQuote(val) {
        return "'" + String(val === undefined || val === null ? "" : val).replace(/'/g, "'\\''") + "'";
    }

    function formatSeconds(sec) {
        const s = Math.max(0, Math.floor(sec));
        const hrs = Math.floor(s / 3600);
        const mins = Math.floor((s % 3600) / 60);
        const rem = s % 60;
        const mm = hrs > 0 ? ("0" + mins).slice(-2) : String(mins);
        const ss = ("0" + rem).slice(-2);
        return hrs > 0 ? (hrs + ":" + mm + ":" + ss) : (mm + ":" + ss);
    }

    function startMinutes(mins, label, breakMode) {
        const clampedMins = Math.max(1, Math.min(180, Math.round(Number(mins || 25))));
        const secs = clampedMins * 60;
        completed = false;
        isBreakMode = breakMode === true;
        sessionLabel = label && label.length > 0
            ? label
            : (isBreakMode ? i18n("Break") : i18n("Focus"));
        totalSeconds = secs;
        remainingSeconds = secs;
        running = true;
    }

    function togglePause() {
        if (completed) {
            const nextBreak = !isBreakMode;
            startMinutes(
                nextBreak ? defaultBreakMinutes : defaultPomodoroMinutes,
                nextBreak ? i18n("Break") : i18n("Focus"),
                nextBreak
            );
            return;
        }
        if (remainingSeconds <= 0) {
            startMinutes(defaultPomodoroMinutes, i18n("Focus"), false);
            return;
        }
        running = !running;
    }

    function addSeconds(deltaSec) {
        const d = Math.round(Number(deltaSec || 0));
        if (d === 0) {
            return;
        }
        if (!hasActiveTimer || completed) {
            if (d > 0) {
                completed = false;
                isBreakMode = false;
                sessionLabel = i18n("Timer");
                totalSeconds = d;
                remainingSeconds = d;
                running = true;
            }
            return;
        }
        const nextRem = Math.max(10, remainingSeconds + d);
        remainingSeconds = nextRem;
        if (nextRem > totalSeconds) {
            totalSeconds = nextRem;
        }
    }

    function reset() {
        running = false;
        completed = false;
        totalSeconds = 0;
        remainingSeconds = 0;
        isBreakMode = false;
        sessionLabel = i18n("Focus");
    }

    function dismissCompleted() {
        if (completed) {
            reset();
        }
    }

    Timer {
        id: countdownTimer
        interval: 1000
        repeat: true
        running: timerCtrl.running
        onTriggered: {
            if (timerCtrl.remainingSeconds > 1) {
                timerCtrl.remainingSeconds -= 1;
            } else {
                timerCtrl.remainingSeconds = 0;
                timerCtrl.running = false;
                timerCtrl.completed = true;
                timerCtrl.timerFinished(timerCtrl.sessionLabel, timerCtrl.isBreakMode);
                if (timerCtrl.notifyOnFinish && !timerCtrl.sandboxMode) {
                    const title = timerCtrl.isBreakMode
                        ? i18n("Break finished")
                        : i18n("%1 finished", timerCtrl.sessionLabel);
                    const body = i18n("Dynamic Island timer completed.");
                    const cmd = "notify-send -a " + timerCtrl.shQuote("macOS 27 Dynamic Island")
                        + " -i alarm-symbolic " + timerCtrl.shQuote(title) + " " + timerCtrl.shQuote(body);
                    timerCtrl.runCommandRequested(cmd);
                }
            }
        }
    }
}

