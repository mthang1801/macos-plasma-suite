import QtQuick
import QtTest
import org.kde.plasma.plasma5support as Plasma5Support
import "plasmoids/visualintelligence/contents/ui" as VI
import "plasmoids/visualintelligence/contents/ui/shared/CommandSlots.js" as CommandSlots

// Started by test_agent_transport.py, one function at a time, with a fake agent on a private bus.
Item {
    id: root

    property string apiUrl: ""
    property string imagePath: ""

    function i18n(text) {
        return String(text);
    }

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

    Component {
        id: widget
        VI.VisualIntelligenceController {
            aiProvider: "openai"
            aiApiKey: "DUMMY-KEY-1f2e3d"
            aiBaseUrl: root.apiUrl
            framePath: root.imagePath
        }
    }

    TestCase {
        name: "AgentTransport"

        property var ctrl: null

        function initTestCase() {
            observer.connectSource("printenv VI_TEST_API VI_TEST_IMAGE");
            tryVerify(() => root.imagePath.length > 0, 5000);
        }

        function init() {
            ctrl = widget.createObject(root);
        }

        function cleanup() {
            tryVerify(() => CommandSlots.trackedCount() === 0, 10000, "a command name was never released");
            for (const name of observer.names) {
                verify(!/DUMMY/.test(name), "secret in source name: " + name);
            }
            ctrl.destroy();
        }

        function hasProgram() {
            return String(ctrl.program || "").length > 0;
        }

        function test_all_with_the_agent() {
            // The widget asks for the languages when it starts.
            tryVerify(hasProgram, 5000);
            ctrl.analyzeFullFrame();
            tryCompare(ctrl, "phase", "results", 10000);
            compare(ctrl.errorMessage, "");
            ctrl.analyzeRegionNorm(0, 0, 0.5, 0.5);
            tryCompare(ctrl, "phase", "results", 10000);
            compare(ctrl.cropWidth, 200);
            ctrl.copyText("DUMMY text");
            tryCompare(ctrl, "statusToast", "Copied to clipboard", 10000);
            ctrl.copyImage();
            tryCompare(ctrl, "statusToast", "Image copied to clipboard", 10000);
            ctrl.saveCrop();
            tryCompare(ctrl, "statusToast", "Saved screenshot crop", 10000);
            ctrl.askAi("DUMMY-PROMPT");
            tryCompare(ctrl, "aiLoading", false, 10000);
            compare(ctrl.aiAnswer, "api answer");
            ctrl.startCapture("monitor");
            tryCompare(ctrl, "phase", "idle", 10000);
            compare(ctrl.errorMessage, "spectacle command not found");
        }

        // The program ends with 2, or is not there.
        function test_python_answers() {
            tryVerify(hasProgram, 5000);
            ctrl.copyText("DUMMY text");
            tryCompare(ctrl, "statusToast", "Copied to clipboard", 10000);
            ctrl.askAi("DUMMY-PROMPT");
            tryCompare(ctrl, "aiLoading", false, 10000);
            compare(ctrl.aiAnswer, "api answer");
        }

        // The first request still runs when the agent comes.
        function test_agent_comes_later() {
            verify(!hasProgram());
            ctrl.copyText("DUMMY before");
            tryVerify(hasProgram, 8000);
            compare(CommandSlots.trackedCount(), 1);
            ctrl.copyText("DUMMY after");
            compare(CommandSlots.trackedCount(), 2);
            const files = () => new Set(observer.names.map(name => (/request-\S*\.ini/.exec(name) || [""])[0])
                .filter(file => file));
            tryVerify(() => files().size === 2, 2000, observer.names.join("\n"));
        }

        function test_removed_with_the_agent() {
            ignoreWarning(/QProcess: Destroyed while process .* is still running/);
            tryVerify(hasProgram, 5000);
            const other = widget.createObject(root);
            tryVerify(() => String(other.program).length > 0, 5000);
            other.copyText("DUMMY of a removed widget");
            verify(CommandSlots.trackedCount() > 0);
            other.destroy();
        }
    }
}
