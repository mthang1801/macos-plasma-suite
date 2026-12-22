import QtQuick
import QtTest
import org.kde.plasma.plasma5support as Plasma5Support
import "plasmoids/visualintelligence/contents/ui" as VI
import "plasmoids/visualintelligence/contents/ui/shared/CommandSlots.js" as CommandSlots

// Started by test_secret_transport.py, which stages the widget and provides the fake API, tools and environment.
Item {
    id: root

    property string apiUrl: ""
    property string imagePath: ""

    function i18n(text) {
        return String(text);
    }

    // Sees the name of every command any DataSource runs on the shared executable engine.
    Plasma5Support.DataSource {
        id: observer
        engine: "executable"
        property var names: []
        onSourceAdded: sourceName => names.push(sourceName)
        onNewData: (sourceName, data) => {
            disconnectSource(sourceName);
            const lines = String(data.stdout || "").split("\n");
            root.apiUrl = lines[0];
            root.imagePath = lines[1];
        }
    }

    VI.VisualIntelligenceController {
        id: ctrl
        aiProvider: "openai"
        aiApiKey: "DUMMY-KEY-1f2e3d"
        aiBaseUrl: root.apiUrl
        ocrText: "DUMMY-OCR = a, b\nline 2"
    }

    // A second screen: same process, same engine, same slots.
    Component {
        id: otherWidget
        VI.VisualIntelligenceController {}
    }

    TestCase {
        name: "SecretTransport"

        function waitForIdle() {
            tryVerify(() => CommandSlots.trackedCount() === 0, 10000, "a command name was never released");
        }

        function commandNames() {
            return new Set(observer.names.filter(name => name.indexOf("vi_engine.py") >= 0));
        }

        function initTestCase() {
            observer.connectSource("printenv VI_TEST_API VI_TEST_IMAGE");
            tryVerify(() => root.imagePath.length > 0, 5000);
            ctrl.framePath = root.imagePath;
        }

        function init() {
            waitForIdle();
            observer.names = [];
        }

        function cleanup() {
            waitForIdle();
            ctrl.statusToast = "";
            verify(observer.names.some(name => name.indexOf("vi_engine.py") >= 0));
            for (const name of observer.names) {
                verify(!/DUMMY/.test(name), "secret in source name: " + name);
            }
        }

        function test_ask() {
            ctrl.askAi("DUMMY-PROMPT it's \"quoted\"; $(false) %41 \\ é 🙂\nsecond line");
            verify(ctrl.aiLoading);
            tryCompare(ctrl, "aiLoading", false, 10000);
            compare(ctrl.aiAnswer, "api answer");
            compare(ctrl.aiProviderUsed, "openai (gpt-4o-mini)");
        }

        function test_copy_1_text() {
            ctrl.copyText(ctrl.ocrText);
            tryCompare(ctrl, "statusToast", "Copied to clipboard", 10000);
        }

        function test_copy_2_wifi_password() {
            ctrl.copyQrAction({ kind: "wifi", raw: "x", meta: { ssid: "home", password: "DUMMY-WIFI-pass" } });
            tryCompare(ctrl, "statusToast", "Copied to clipboard", 10000);
        }

        function test_copy_3_image() {
            ctrl.copyImage();
            tryCompare(ctrl, "statusToast", "Image copied to clipboard", 10000);
        }

        function test_names_are_reused() {
            for (let i = 0; i < 6; ++i) {
                ctrl.statusToast = "";
                ctrl.copyText("DUMMY same text");
                tryCompare(ctrl, "statusToast", "Copied to clipboard", 10000);
                waitForIdle();
            }
            compare(commandNames().size, 1);
        }

        function test_simultaneous_requests_do_not_mix() {
            const other = otherWidget.createObject(root);
            for (let i = 0; i < 4; ++i) {
                ctrl.copyText("DUMMY left " + i);
                other.copyText("DUMMY right " + i);
            }
            ctrl.askAi("DUMMY-PROMPT at the same time");
            tryCompare(ctrl, "aiLoading", false, 10000);
            waitForIdle();
            compare(ctrl.aiAnswer, "api answer");
            compare(Array.from(commandNames()).filter(name => name.indexOf("copy-text") >= 0).length, 8);
            other.destroy();
        }

        function test_widget_removed_during_a_request_frees_its_name() {
            ignoreWarning(/QProcess: Destroyed while process .* is still running/);
            const closedPort = "http://127.0.0.1:9";
            const other = otherWidget.createObject(root, { aiProvider: "openai", aiApiKey: "DUMMY", aiBaseUrl: closedPort });
            other.askAi("DUMMY-PROMPT of a removed widget");
            verify(CommandSlots.trackedCount() > 0);
            other.destroy();
            waitForIdle();
        }

        function test_languages() {
            ctrl.availableLangs = null;
            ctrl.refreshLanguages();
            tryVerify(() => ctrl.availableLangs !== null, 10000);
        }

        function test_save_image() {
            ctrl.saveCrop();
            tryCompare(ctrl, "statusToast", "Saved screenshot crop", 10000);
        }
    }
}
