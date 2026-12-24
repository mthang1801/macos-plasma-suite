import QtQuick
import QtTest

// The weather, devices and world clocks of NotificationsController.qml, with and without the agent.
HelperCase {
    id: testCase
    name: "NotificationWidgets"

    uiDir: "plasmoids/notifications/contents/ui/"
    controlDir: "/tmp/macosglass-test-widgets"
    readonly property var devices: ({ ok: true, devices: [{ id: "1", name: "Phone", battery: 80, charging: false }] })
    readonly property var zones: ({ ok: true, offsets: { "Asia/Tokyo": 540 } })
    answers: ({
        "weather Huế C": { ok: true, location: "Huế", temp: 20, unit: "C" },
        "weather Hà Nội C": { ok: true, location: "Hà Nội", temp: 15, unit: "C" },
        "weather Hà Nội F": { ok: true, location: "Hà Nội", temp: 59, unit: "F" },
        weather: { ok: true, location: "?", temp: 1, unit: "C" },
        kdeconnect: devices, devices: devices, tzoffsets: zones, zones: zones
    })

    function make(properties) {
        return create("NotificationsController.qml", Object.assign({ weatherLocation: "Huế",
            worldClockZones: "Tokyo=Asia/Tokyo" }, properties || {}));
    }

    function agent(more) {
        startAgent(Object.assign({ tools: { Program: program } }, more || {}));
    }

    function tryAll(ctrl) {
        tryVerify(function() {
            return ctrl.weatherData.ok && ctrl.kdeConnectDevices.length > 0 && ctrl.worldClockOffsets["Asia/Tokyo"] === 540;
        }, 5000);
    }

    function sorted() {
        return linesOf("log").sort().join("\n");
    }

    function cleanup() {
        killAgent();
    }

    function test_no_python_with_agent() {
        agent({ get_delay_ms: 300 });
        const ctrl = make();
        wait(150);
        compare(log(), "", "nobody is asked before it is known who is there");
        tryAll(ctrl);
        compare(ctrl.weatherData.temp, 20);
        compare(ctrl.weatherData.loading, false);
        verify(ctrl.lastWeatherFetchMs > 0);
        compare(ctrl.kdeConnectDevices[0].name, "Phone");
        // Right after an answer Plasma still has the command, and gives the same answer again.
        wait(200);
        ctrl.refreshWeather(true);
        ctrl.onDrawerOpened();
        wait(600);
        compare(sorted(), ['agent ["devices"]', 'agent ["devices"]', 'agent ["weather", "Huế", "C", "--force"]',
            'agent ["weather", "Huế", "C"]', 'agent ["zones", "Tokyo=Asia/Tokyo"]',
            'agent ["zones", "Tokyo=Asia/Tokyo"]'].join("\n"));
    }

    function test_python_without_agent() {
        const ctrl = make();
        tryAll(ctrl);
        compare(sorted(), 'python ["kdeconnect"]\npython ["tzoffsets", "Tokyo=Asia/Tokyo"]\npython ["weather", "Huế", "C"]');
    }

    function test_older_program_uses_python() {
        put("refuse", "");
        agent();
        const ctrl = make();
        tryAll(ctrl);
        compare(linesOf("log").length, 6);
    }

    function test_agent_goes() {
        agent();
        const ctrl = make();
        tryAll(ctrl);
        killAgent();
        wait(300);
        ctrl.refreshWeather(false);
        tryVerify(function() { return linesOf("log").pop() === 'python ["weather", "Huế", "C"]'; }, 3000);
    }

    // A list of zones may hold the words of the other commands.
    function test_answers_go_to_their_widget() {
        const ctrl = make({ worldClockZones: "a weather b=Asia/Tokyo, kdeconnect=Asia/Tokyo", showWeatherWidget: false });
        const before = ctrl.weatherData;
        tryVerify(function() { return ctrl.worldClockOffsets["Asia/Tokyo"] === 540; }, 5000);
        tryVerify(function() { return ctrl.kdeConnectDevices.length === 1; }, 5000);
        compare(ctrl.weatherData, before);
        compare(ctrl.lastWeatherFetchMs, 0);
    }

    function test_place_with_quotes_and_spaces_data() {
        return [{ tag: "agent" }, { tag: "python" }];
    }

    function test_place_with_quotes_and_spaces(row) {
        if (row.tag === "agent") {
            agent();
        }
        make({ weatherLocation: "  Saint-Jean d'Acre \"$HOME\" `x` ", weatherUnit: "f", showDevicesWidget: false,
            showWorldClocksWidget: false });
        tryLog(row.tag + ' ["weather", "Saint-Jean d\'Acre \\"$HOME\\" `x`", "F"]');
    }

    function test_a_late_answer_for_another_place_is_dropped() {
        const ctrl = make({ showDevicesWidget: false, showWorldClocksWidget: false });
        tryCompare(ctrl, "lastWeatherFetchMs", 0, 100);
        put("hold-weather", "");
        ctrl.weatherLocation = "Hà Nội";
        ctrl.weatherUnit = "F";
        tryVerify(function() { return linesOf("log").length >= 1; }, 3000);
        wait(300);
        const seen = [];
        ctrl.weatherDataChanged.connect(function() { seen.push(ctrl.weatherData.temp); });
        sh("rm " + quoted(controlDir + "/hold-weather"));
        tryVerify(function() { return seen.length > 0; }, 3000);
        wait(500);
        compare(seen.join(), "59");
    }

    // At the start the settings arrive one after the other.
    function test_only_the_newest_waits_at_the_start() {
        agent({ get_delay_ms: 300 });
        const ctrl = make({ showDevicesWidget: false, showWorldClocksWidget: false });
        ctrl.weatherLocation = "Hà Nội";
        tryVerify(function() { return ctrl.weatherData.ok; }, 3000);
        wait(300);
        compare(ctrl.weatherData.temp, 15);
        compare(log(), 'agent ["weather", "Hà Nội", "C"]');
    }

    function test_nothing_said() {
        put("python.json", "{");
        const ctrl = make();
        tryVerify(function() { return linesOf("log").length === 3; }, 3000);
        wait(300);
        compare(ctrl.weatherData.loading, true);
        compare(ctrl.kdeConnectDevices.length, 0);
    }

    function test_turned_off_widgets_ask_nothing() {
        agent();
        make({ showWeatherWidget: false, showDevicesWidget: false, showWorldClocksWidget: false });
        wait(700);
        compare(log(), "");
    }
}
