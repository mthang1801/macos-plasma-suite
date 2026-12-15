import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

KCM.SimpleKCM {
    id: configRoot

    property int cfg_captureMethod: 0
    property alias cfg_ocrLanguage: ocrLangField.text
    property alias cfg_autoCopyOcr: autoCopyCheck.checked
    property alias cfg_autoOpenSingleQrUrl: autoQrCheck.checked
    property string cfg_aiProvider: "auto"
    property alias cfg_aiApiKey: aiKeyField.text
    property alias cfg_aiBaseUrl: aiBaseField.text
    property alias cfg_aiModel: aiModelField.text

    Kirigami.FormLayout {
        anchors.left: parent.left
        anchors.right: parent.right

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Screen Capture & Shortcut (Shift+Meta+Space)")
        }

        ComboBox {
            Kirigami.FormData.label: i18n("Capture method:")
            model: [
                i18n("macOS Glass Freeze-Frame Overlay (Recommended)"),
                i18n("KDE Spectacle Region Picker")
            ]
            currentIndex: Math.max(0, Math.min(1, configRoot.cfg_captureMethod))
            onActivated: function(index) {
                configRoot.cfg_captureMethod = index;
            }
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Local OCR & QR Scanning")
        }

        TextField {
            id: ocrLangField
            Kirigami.FormData.label: i18n("OCR language(s):")
            placeholderText: "eng (or eng+vie)"
        }

        CheckBox {
            id: autoCopyCheck
            Kirigami.FormData.label: i18n("Automation:")
            text: i18n("Automatically copy extracted OCR text to clipboard")
        }

        CheckBox {
            id: autoQrCheck
            text: i18n("Automatically open link if a single URL QR code is scanned")
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Ask Visual AI (Optional, Explicit Trigger Only)")
        }

        ComboBox {
            Kirigami.FormData.label: i18n("AI provider:")
            model: ["auto", "gemini", "openai", "ollama", "cli_gemini", "cli_claude"]
            currentIndex: Math.max(0, model.indexOf(String(configRoot.cfg_aiProvider || "auto")))
            onActivated: function(index) {
                configRoot.cfg_aiProvider = model[index];
            }
        }

        TextField {
            id: aiKeyField
            Kirigami.FormData.label: i18n("API key:")
            echoMode: TextInput.Password
            placeholderText: i18n("Optional (uses GEMINI_API_KEY / OPENAI_API_KEY env if blank)")
        }

        TextField {
            id: aiBaseField
            Kirigami.FormData.label: i18n("Base URL:")
            placeholderText: i18n("Optional (e.g. http://127.0.0.1:11434 or custom OpenAI endpoint)")
        }

        TextField {
            id: aiModelField
            Kirigami.FormData.label: i18n("Model ID:")
            placeholderText: i18n("Optional (e.g. gemini-2.5-flash, gpt-4o-mini, llama3.2-vision)")
        }
    }
}
