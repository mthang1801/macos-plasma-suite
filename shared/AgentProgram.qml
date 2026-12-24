import QtQuick
import org.kde.plasma.plasma5support as Plasma5Support
import "AgentCommand.js" as AgentCommand

// Runs subcommands of macosglass-agent, or the Python helper that does the same when there is no agent, or
// one that does not know them. At the start they wait until it is known whether there is an agent.
Item {
    id: runner

    visible: false

    property alias agentObjectUrl: link.objectUrl

    property var early: new Map()        // topic -> what to run, only the newest
    property var running: new Map()      // command -> { topic, number, done }
    property var newest: new Map()       // topic -> number of its last request
    property int count: 0

    // done(answer), null when nothing readable was said. Only the last request of a topic is answered.
    // The words are plain texts.
    function run(topic, words, helper, helperWords, done) {
        const number = ++count;
        newest.set(topic, number);
        const start = function() {
            const command = AgentCommand.build(String(link.values.Program || ""), quoted(words), helper,
                quoted(helperWords));
            running.set(command, { topic: topic, number: number, done: done });
            // While the same command still runs, its answer is the one to come.
            engine.connectSource(command);
        };
        if (link.waiting) {
            early.set(topic, start);
        } else {
            start();
        }
    }

    function quoted(words) {
        return words.map(AgentCommand.quote).join(" ");
    }

    function parse(text) {
        try {
            const answer = JSON.parse(text);
            return answer && typeof answer === "object" ? answer : null;
        } catch (e) {
            return null;
        }
    }

    AgentLink {
        id: link

        objectPath: "/org/macosglass/Agent/Tools"
        interfaceName: "org.macosglass.Agent.Tools1"

        onWaitingChanged: {
            const waited = Array.from(runner.early.values());
            runner.early.clear();
            waited.forEach(function(start) { start(); });
        }
    }

    Plasma5Support.DataSource {
        id: engine
        engine: "executable"
        connectedSources: []

        onNewData: function(sourceName, data) {
            const request = runner.running.get(sourceName);
            runner.running.delete(sourceName);
            disconnectSource(sourceName);
            if (request && runner.newest.get(request.topic) === request.number) {
                request.done(runner.parse(String(data.stdout || "")));
            }
        }
    }
}
