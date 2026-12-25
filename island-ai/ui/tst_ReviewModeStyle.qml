import QtQuick
import QtQuick.Controls as C
import QtTest

// The KDE desktop style treats a ComboBox contentItem as a TextInput. Run this file with
// QT_QUICK_CONTROLS_STYLE=org.kde.desktop as well: failOnWarning then covers the real style.
Item {
    id: scene
    width: 440
    height: 600

    Loader { id: loader; width: 368 }

    TestCase {
        name: "ReviewModeStyle"
        when: windowShown

        function findByName(node, name) {
            if (!node)
                return null
            if (node.objectName === name)
                return node
            for (let i = 0; node.children && i < node.children.length; ++i) {
                const hit = findByName(node.children[i], name)
                if (hit)
                    return hit
            }
            return null
        }

        function test_content_item_has_the_members_the_kde_style_reads() {
            failOnWarning(/TypeError|ReferenceError/)
            loader.setSource("TrialChat.qml", { transportEnabled: false })
            tryCompare(loader, "status", Loader.Ready)
            const review = findByName(loader.item, "aiReviewMode")
            verify(review instanceof C.ComboBox)
            const label = review.contentItem
            compare(label.text, "Ask Review")
            compare(typeof label.positionToRectangle, "function")
            compare(label.positionToRectangle(label.selectionStart), Qt.rect(0, 0, 0, 0))
            compare(label.selectedText, "")
            wait(50)
            loader.setSource("")
        }
    }
}
