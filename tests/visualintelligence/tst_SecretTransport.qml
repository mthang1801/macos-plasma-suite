import QtQuick
import QtTest
import org.kde.plasma.plasma5support as Plasma5Support
import "../../plasmoids/visualintelligence/contents/ui" as VI

// Started by test_secret_transport.py, which provides the fake API, tools and environment.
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

    TestCase {
        name: "SecretTransport"

        function initTestCase() {
            observer.connectSource("printenv VI_TEST_API VI_TEST_IMAGE");
            tryVerify(() => root.imagePath.length > 0, 5000);
            ctrl.framePath = root.imagePath;
        }

        function cleanup() {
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
