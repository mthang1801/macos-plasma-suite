.pragma library

var text = ""
var cursor = 0
// The turn on its way: its text, and the turns used before it.
var sent = null
// The last voice notice shown. The broker repeats it until the next verb.
var voiceNotice = ""

function clear() {
    text = ""
    cursor = 0
}

// Recording and clip lengths as mm:ss.
function clock(seconds) {
    const s = Math.max(0, Math.floor(Number(seconds) || 0))
    const two = n => (n < 10 ? "0" : "") + n
    return two(Math.floor(s / 60)) + ":" + two(s % 60)
}

// For a call whose panel is gone. It must not live in the destroyed component.
function release(call) {
    if (call)
        call.destroy()
}
