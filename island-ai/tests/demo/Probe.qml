// Added by record.sh to its private copy of the tab, never to the tab itself:
// prints where the tab's named and labelled items are, so that the pointer can find them.
    Timer {
        interval: 150
        running: true
        repeat: true
        property string last: ""
        onTriggered: {
            const out = []
            const walk = item => {
                if (!item || !item.visible || item.opacity === 0)
                    return
                const name = String(item.objectName || "")
                const label = typeof item.text === "string" ? item.text.slice(0, 80) : ""
                if (name.indexOf("ai") === 0 || name.indexOf("answer") === 0 || label !== "") {
                    const at = item.mapToItem(null, 0, 0)
                    out.push([name, Math.round(at.x), Math.round(at.y), Math.round(item.width), Math.round(item.height), label])
                }
                const kids = item.children
                for (let i = 0; i < kids.length; ++i)
                    walk(kids[i])
            }
            walk(chat.Window.contentItem)
            const now = JSON.stringify(out)
            if (now !== last) {
                last = now
                console.log("GEO " + now)
            }
        }
    }
