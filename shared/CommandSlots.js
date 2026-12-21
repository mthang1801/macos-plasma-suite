.pragma library

// Reuse command names so Plasma5Support does not retain unbounded source keys.
// Call release only from sourceRemoved so connectSource cannot replay a source still dropping.
// One state for all instances of a widget: they share the engine, so equal names merge their commands.
// A Set, because add/delete on a plain object can segfault Qt 6.10's JS engine.
const inUse = new Set();

function acquire(base, label) {
    const prefix = base + " #" + label + "=";
    for (let slot = 0; ; ++slot) {
        const name = prefix + slot;
        if (!inUse.has(name)) {
            inUse.add(name);
            return name;
        }
    }
}

function release(name) {
    inUse.delete(name);
}

function trackedCount() {
    return inUse.size;
}
