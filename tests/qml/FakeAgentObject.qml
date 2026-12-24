import QtQuick

// Stands in for shared/AgentObject.qml: a test says what the agent does.
QtObject {
    id: fake

    property string objectPath: ""
    property string interfaceName: ""
    property bool ready: false
    property bool absent: false
    property var values: ({})
    property var calls: []      // { member, args, limit, done, late }, in the order they came

    signal updated(var changedValues)

    function call(member, args, limit, done, late) {
        calls.push({ member: member, args: args, limit: limit, done: done, late: late });
    }

    // ---- for the tests ----

    function say(changed) {
        for (const name in changed) {
            values[name] = changed[name];
        }
        ready = values.Ready === true;
        updated(changed);
    }

    function go() {
        values = ({});
        ready = false;
        updated({});
    }

    function members() {
        return calls.map(function(c) { return c.member + (c.args.length > 0 ? " " + c.args.join() : ""); }).join(", ");
    }
}
