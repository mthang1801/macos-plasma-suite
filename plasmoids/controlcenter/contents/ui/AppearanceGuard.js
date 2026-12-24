.pragma library

// The theme switch and the glass level both write the tint: one change at a time, for all Control Centers.
// Requests are { owner, kind, start }; the owner calls end() when its change is done, and leave() when it goes.
let current = null;
let waiting = [];

// A theme switch that runs or waits already is not asked for again; of the glass levels that wait, the
// newest is the one that counts.
function request(owner, kind, start) {
    if (kind === "theme" && [current].concat(waiting).some(function(one) { return one && one.kind === kind; })) {
        return;
    }
    waiting = waiting.filter(function(one) { return one.kind !== kind; });
    waiting.push({ owner: owner, kind: kind, start: start });
    next();
}

function next() {
    if (current === null && waiting.length > 0) {
        current = waiting.shift();
        current.start();
    }
}

function end(owner) {
    if (current !== null && current.owner === owner) {
        current = null;
        next();
    }
}

function leave(owner) {
    waiting = waiting.filter(function(one) { return one.owner !== owner; });
    end(owner);
}

function isBusy(owner) {
    return [current].concat(waiting).some(function(one) { return one && one.owner === owner; });
}
