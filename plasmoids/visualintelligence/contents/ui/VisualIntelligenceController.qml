import QtCore
import QtQuick
import org.kde.plasma.plasma5support as Plasma5Support
import "shared"
import "shared/AgentCommand.js" as AgentCommand
import "shared/CommandSlots.js" as CommandSlots

Item {
    id: ctrl

    visible: false

    property bool sandboxMode: false
    property string ocrLanguage: "eng"
    property bool autoCopyOcr: false
    property bool autoOpenSingleQrUrl: false
    property string aiProvider: "auto"
    property string aiApiKey: ""
    property string aiBaseUrl: ""
    property string aiModel: ""

    property string phase: "idle" // "idle" | "capturing" | "selecting" | "analyzing" | "results"
    property bool silentCaptureError: false
    property string lastCaptureMode: "monitor"
    property string framePath: ""
    property int frameWidth: 0
    property int frameHeight: 0
    property string cropPath: ""
    property int cropWidth: 0
    property int cropHeight: 0

    property string ocrText: ""
    property string ocrBackend: ""
    property string activeOcrLang: "eng"
    property var availableLangs: null
    property var qrCodes: null
    property var entities: null

    property string aiAnswer: ""
    property bool aiLoading: false
    property string aiProviderUsed: ""

    property string statusToast: ""
    property string errorMessage: ""

    signal captureReady()
    signal analysisReady()
    signal cancelled()

    readonly property string enginePath: decodeURIComponent(
        Qt.resolvedUrl("../code/vi_engine.py").toString().replace(/^file:\/\//, "")
    )

    // The agent's program; empty while there is none, then Python does the work.
    property string program: ""
    // At the start nobody waits for the languages, so they are asked for once it is known who answers.
    property bool wantsLanguages: false

    AgentLink {
        id: link

        objectPath: "/org/macosglass/Agent/Tools"
        interfaceName: "org.macosglass.Agent.Tools1"

        onUpdated: ctrl.program = String(values.Program || "")
        onWaitingChanged: {
            if (ctrl.wantsLanguages) {
                ctrl.refreshLanguages();
            }
        }
    }

    function showToast(msg) {
        const text = String(msg || "").trim();
        if (text.length === 0) {
            return;
        }
        statusToast = text;
        toastTimer.restart();
    }

    Timer {
        id: toastTimer
        interval: 2200
        repeat: false
        onTriggered: ctrl.statusToast = ""
    }

    Plasma5Support.DataSource {
        id: execEngine
        engine: "executable"
        connectedSources: []

        onNewData: function(sourceName, data) {
            disconnectSource(sourceName);
            const raw = String(data.stdout || "").trim();
            if (raw.length === 0) {
                if (ctrl.phase === "capturing" || ctrl.phase === "analyzing") {
                    ctrl.phase = "idle";
                    ctrl.errorMessage = i18n("Vision engine returned empty response");
                }
                ctrl.aiLoading = false;
                return;
            }
            let parsed = null;
            try {
                parsed = JSON.parse(raw);
            } catch (e) {
                ctrl.aiLoading = false;
                if (ctrl.phase === "capturing" || ctrl.phase === "analyzing") {
                    ctrl.phase = "idle";
                    ctrl.errorMessage = i18n("Failed to parse Vision engine JSON");
                }
                return;
            }
            if (!parsed || typeof parsed !== "object") {
                return;
            }

            const act = String(parsed.action || "");
            if (act === "capture") {
                const silentErr = ctrl.silentCaptureError;
                ctrl.silentCaptureError = false;
                if (parsed.ok !== true) {
                    ctrl.phase = "idle";
                    if (parsed.cancelled === true) {
                        ctrl.cancelled();
                    } else if (!silentErr) {
                        ctrl.errorMessage = String(parsed.error || i18n("Screen capture failed"));
                        ctrl.showToast(ctrl.errorMessage);
                    }
                    return;
                }
                ctrl.framePath = String(parsed.imagePath || "");
                ctrl.frameWidth = Math.max(0, Number(parsed.width || 0));
                ctrl.frameHeight = Math.max(0, Number(parsed.height || 0));
                ctrl.lastCaptureMode = String(parsed.mode || "monitor");
                ctrl.errorMessage = "";
                ctrl.aiAnswer = "";
                ctrl.aiProviderUsed = "";

                if (ctrl.lastCaptureMode === "region" || ctrl.lastCaptureMode === "window" || ctrl.lastCaptureMode === "clipboard") {
                    ctrl.phase = "analyzing";
                    ctrl.captureReady();
                    Qt.callLater(function() {
                        ctrl.analyzeFullFrame();
                    });
                } else {
                    ctrl.phase = "selecting";
                    ctrl.captureReady();
                }
                return;
            }

            if (act === "analyze") {
                if (parsed.ok !== true) {
                    ctrl.phase = "results";
                    ctrl.errorMessage = String(parsed.error || i18n("Analysis failed"));
                    ctrl.showToast(ctrl.errorMessage);
                    return;
                }
                ctrl.cropPath = String(parsed.cropPath || ctrl.framePath);
                ctrl.cropWidth = Math.max(0, Number(parsed.cropWidth || 0));
                ctrl.cropHeight = Math.max(0, Number(parsed.cropHeight || 0));
                ctrl.ocrText = String(parsed.text || "");
                ctrl.ocrBackend = String(parsed.ocrBackend || "");
                ctrl.activeOcrLang = String(parsed.ocrLang || ctrl.ocrLanguage || "eng");
                if (Array.isArray(parsed.availableLangs) && parsed.availableLangs.length > 0) {
                    ctrl.availableLangs = parsed.availableLangs;
                }
                ctrl.qrCodes = Array.isArray(parsed.qrCodes) ? parsed.qrCodes : [];
                ctrl.entities = Array.isArray(parsed.entities) ? parsed.entities : [];
                ctrl.aiAnswer = "";
                ctrl.aiProviderUsed = "";
                ctrl.errorMessage = "";
                ctrl.phase = "results";
                ctrl.analysisReady();

                if (ctrl.autoCopyOcr && ctrl.ocrText.trim().length > 0) {
                    ctrl.copyText(ctrl.ocrText);
                }
                if (ctrl.autoOpenSingleQrUrl && ctrl.qrCodes.length === 1 && ctrl.qrCodes[0].kind === "url") {
                    ctrl.openUrl(ctrl.qrCodes[0].raw);
                }
                return;
            }

            if (act === "ask") {
                ctrl.aiLoading = false;
                if (parsed.ok === true) {
                    ctrl.aiAnswer = String(parsed.answer || "");
                    ctrl.aiProviderUsed = String(parsed.provider || "");
                } else {
                    ctrl.aiAnswer = String(parsed.error || i18n("AI request failed"));
                    ctrl.aiProviderUsed = "error";
                }
                return;
            }

            if (act === "copy-text") {
                ctrl.showToast(parsed.ok === true ? i18n("Copied to clipboard") : i18n("Clipboard copy failed"));
            } else if (act === "copy-image") {
                ctrl.showToast(parsed.ok === true ? i18n("Image copied to clipboard") : i18n("Image copy failed"));
            } else if (act === "save-image") {
                ctrl.showToast(parsed.ok === true ? i18n("Saved screenshot crop") : i18n("Save failed"));
            } else if (act === "langs" && parsed.ok === true && Array.isArray(parsed.langs) && parsed.langs.length > 0) {
                ctrl.availableLangs = parsed.langs;
            }
        }

        onSourceRemoved: function(sourceName) {
            CommandSlots.release(ctrl.slotName(sourceName));
        }
    }

    Component {
        id: requestFile

        Settings {}
    }

    // Keeps a second process with the same runtime directory (a preview beside the panel) off these files.
    readonly property string requestPrefix: "request-" + Math.floor(Math.random() * 1e9)

    // The AI key, prompt and screen text go through a one-shot file, never through the command: any user can
    // read a command line, and plasmashell keeps every command string until logout. Settings writes the file
    // without a shell, in the runtime directory that Qt keeps private (0700); whoever reads it deletes it.
    function storeRequest(fileName, request) {
        const runtimeDir = String(StandardPaths.writableLocation(StandardPaths.RuntimeLocation));
        if (runtimeDir.length === 0) {
            return "";
        }
        const url = runtimeDir + "/macos-visual-intelligence/" + fileName;
        const json = JSON.stringify(request).replace(/[\u007f-\uffff]/g, function(ch) {
            return "\\u" + ch.charCodeAt(0).toString(16).padStart(4, "0");
        });
        const file = requestFile.createObject(ctrl, { location: url });
        file.setValue("request", encodeURIComponent(json));
        file.sync();
        file.destroy();
        return decodeURIComponent(url.replace(/^file:\/\//, ""));
    }

    function runEngine(argsList, request) {
        if (enginePath.length === 0) {
            return;
        }
        const words = argsList.map(word => AgentCommand.quote(word)).join(" ");
        const python = AgentCommand.build("", "", enginePath, words);
        // The slot counts for both programs: two requests never share a file, also when the agent comes
        // or goes between them.
        const slot = CommandSlots.acquire(python, "vi").slice(python.length);
        let args = words;
        if (request) {
            // The slot number also names the file, so the command stays reusable:
            // ... 'ask' --request-file '/run/user/1000/.../request-123-ask-0.ini' #vi=0
            const fileName = requestPrefix + "-" + argsList[0] + "-" + slot.slice(" #vi=".length) + ".ini";
            args += " --request-file " + AgentCommand.quote(storeRequest(fileName, request));
        }
        execEngine.connectSource(AgentCommand.build(program, "vision " + args, enginePath, args) + slot);
    }

    // The name CommandSlots handed out: only the Python part, without the request file. It reads nothing
    // of this item, since it also runs while that is taken down.
    function slotName(sourceName) {
        const at = sourceName.indexOf("; fi; exec python3 -B ");
        const python = at < 0 ? sourceName : sourceName.slice(at + "; fi; ".length);
        return python.replace(/ --request-file .*(?= #vi=\d+$)/, "");
    }

    function refreshLanguages() {
        wantsLanguages = link.waiting;
        if (!wantsLanguages) {
            runEngine(["langs"]);
        }
    }

    function startCapture(mode, silent) {
        errorMessage = "";
        statusToast = "";
        silentCaptureError = (silent === true);
        phase = "capturing";
        runEngine(["capture", "--mode", String(mode || "monitor")]);
    }

    function analyzeRegionNorm(nx, ny, nw, nh) {
        if (framePath.length === 0) {
            return;
        }
        phase = "analyzing";
        const normStr = [
            Math.max(0, Math.min(1, nx)).toFixed(4),
            Math.max(0, Math.min(1, ny)).toFixed(4),
            Math.max(0.005, Math.min(1, nw)).toFixed(4),
            Math.max(0.005, Math.min(1, nh)).toFixed(4)
        ].join(",");
        runEngine([
            "analyze",
            "--image", framePath,
            "--crop-norm", normStr,
            "--lang", String(ocrLanguage || "eng")
        ]);
    }

    function analyzeFullFrame() {
        if (framePath.length === 0) {
            return;
        }
        phase = "analyzing";
        runEngine([
            "analyze",
            "--image", framePath,
            "--lang", String(ocrLanguage || "eng")
        ]);
    }

    function reRunOcr(langCode) {
        const targetPath = cropPath.length > 0 ? cropPath : framePath;
        if (targetPath.length === 0) {
            return;
        }
        const nextLang = String(langCode || ocrLanguage || "eng").trim();
        phase = "analyzing";
        runEngine([
            "analyze",
            "--image", targetPath,
            "--lang", nextLang
        ]);
    }

    function askAi(promptText) {
        const targetPath = cropPath.length > 0 ? cropPath : framePath;
        aiLoading = true;
        aiAnswer = "";
        aiProviderUsed = "";
        runEngine(["ask"], {
            image: targetPath,
            prompt: String(promptText || ""),
            ocrText: String(ocrText || ""),
            provider: String(aiProvider || "auto"),
            apiKey: String(aiApiKey || ""),
            baseUrl: String(aiBaseUrl || ""),
            model: String(aiModel || "")
        });
    }

    function copyText(text) {
        const val = String(text || "");
        if (val.length === 0) {
            return;
        }
        runEngine(["copy-text"], { text: val });
    }

    function copyImage() {
        const targetPath = cropPath.length > 0 ? cropPath : framePath;
        if (targetPath.length === 0) {
            return;
        }
        runEngine(["copy-image", "--image", targetPath]);
    }

    function saveCrop() {
        const targetPath = cropPath.length > 0 ? cropPath : framePath;
        if (targetPath.length === 0) {
            return;
        }
        runEngine(["save-image", "--image", targetPath]);
    }

    function openUrl(rawUrl) {
        const s = String(rawUrl || "").trim();
        if (s.length > 0) {
            Qt.openUrlExternally(s);
        }
    }

    function copyQrAction(qrObj) {
        if (!qrObj) return;
        const kind = String(qrObj.kind || "text");
        if (kind === "wifi" && qrObj.meta) {
            const pw = String(qrObj.meta.password || "");
            const ssid = String(qrObj.meta.ssid || "");
            copyText(pw.length > 0 ? pw : (ssid.length > 0 ? ssid : qrObj.raw));
            return;
        }
        if (kind === "email" && qrObj.meta && qrObj.meta.email) {
            copyText(String(qrObj.meta.email));
            return;
        }
        if (kind === "phone" && qrObj.meta && qrObj.meta.phone) {
            copyText(String(qrObj.meta.phone));
            return;
        }
        copyText(String(qrObj.raw || ""));
    }

    function resetToSelect() {
        if (framePath.length > 0) {
            phase = "selecting";
        } else {
            phase = "idle";
        }
    }

    function resetAll() {
        phase = "idle";
        errorMessage = "";
        statusToast = "";
        aiLoading = false;
    }

    Component.onCompleted: {
        availableLangs = ["eng"];
        qrCodes = [];
        entities = [];
        refreshLanguages();
    }
}
