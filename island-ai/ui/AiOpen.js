.pragma library

// The openers of every Island of this shell: the one last used at the AI tab
// comes first, and else the first one made.
var openers = []

function add(opener) {
    openers.push(opener)
}

function remove(opener) {
    const at = openers.indexOf(opener)
    if (at !== -1)
        openers.splice(at, 1)
}

function used(opener) {
    remove(opener)
    openers.unshift(opener)
}

function chosen(opener) {
    return openers[0] === opener
}
