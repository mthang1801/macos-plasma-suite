import QtQml

// How fast the machine is just now. A limit in milliseconds says something about the code only on a
// machine of a known speed, and under load everything takes longer. So a fixed piece of plain
// JavaScript is timed between the samples, and what the code took is scaled down by how much longer
// that piece took than it does here when nothing else runs. A faster machine is not scaled: the limit
// stays as written.
QtObject {
    // work() on the machine the limits were set on, nothing else running: 20 threads, Qt 6.10.
    readonly property int idle: 20

    // Of the kind of work the tested code does: strings, a pattern, small objects, a map.
    function work() {
        const seen = new Map();
        const pattern = /[\s<>]/g;
        for (let i = 0; i < 14000; ++i) {
            const text = "some words https://example.com/a" + i + " and more of them";
            pattern.lastIndex = 12;
            if (pattern.test(text)) {
                seen.set(i % 500, { text: text.slice(11, pattern.lastIndex), length: text.length });
            }
        }
        return seen.size;
    }

    // What `run` takes in ms, the best of `samples`, as on that idle machine. `prepare` is not timed.
    // The work is timed right beside every sample, so that both meet the same conditions.
    function cost(run, samples, prepare) {
        let best = 1e9;
        let reference = 1e9;
        for (let i = 0; i < samples; ++i) {
            if (prepare) {
                prepare();
            }
            let start = Date.now();
            work();
            reference = Math.min(reference, Date.now() - start);
            start = Date.now();
            run();
            best = Math.min(best, Date.now() - start);
        }
        return best * Math.min(1, idle / reference);
    }
}
