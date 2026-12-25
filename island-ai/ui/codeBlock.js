.pragma library

// A new code block's Column puts the text under the bar only when a frame is
// polished: wait for that before pressing into the block or measuring it.
function waitPlaced(test, item) {
    while (item.objectName !== "codeBlock")
        item = item.parent
    const named = (node, name) => {
        if (node.objectName === name)
            return node
        for (let i = 0; i < node.children.length; ++i) {
            const hit = named(node.children[i], name)
            if (hit)
                return hit
        }
        return null
    }
    const bar = named(item, "codeBar")
    const text = named(item, "codeText")
    test.tryVerify(() => bar.height > 0 && text.y >= bar.height, 2000, "the code is not under its bar yet")
}
