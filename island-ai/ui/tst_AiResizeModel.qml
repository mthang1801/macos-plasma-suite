import QtQuick
import QtTest

Item {
    id: scene
    width: 400
    height: 400

    property var _models: []

    TestCase {
        name: "AiResizeModel"
        when: windowShown

        function cleanup() {
            for (let i = 0; i < scene._models.length; ++i) {
                if (scene._models[i])
                    scene._models[i].destroy()
            }
            scene._models = []
        }

        function createModel(props) {
            const comp = Qt.createComponent(Qt.resolvedUrl("AiResizeModel.qml"))
            compare(comp.status, Component.Ready,
                "AiResizeModel.qml must load: " + comp.errorString())
            const obj = comp.createObject(scene, props || {})
            verify(obj !== null, "AiResizeModel instance must be created")
            scene._models.push(obj)
            return obj
        }

        function test_defaults_to_min() {
            failOnWarning(/.*/)
            const m = createModel({
                minWidth: 368,
                minHeight: 416,
                availableWidth: 1920,
                availableHeight: 1053
            })
            compare(m.maxWidth, 600)
            compare(m.maxHeight, 800)
            compare(m.userWidth, -1)
            compare(m.userHeight, -1)
            compare(m.dragging, false)
            compare(m.upperWidth, 600)
            compare(m.upperHeight, 800)
            compare(m.effectiveWidth, 368)
            compare(m.effectiveHeight, 416)

            m.minWidth = 390
            m.minHeight = 440
            compare(m.userWidth, -1)
            compare(m.userHeight, -1)
            compare(m.effectiveWidth, 390)
            compare(m.effectiveHeight, 440)
        }

        function test_clamps_to_600x800() {
            failOnWarning(/.*/)
            const m = createModel({
                minWidth: 368,
                minHeight: 416,
                availableWidth: 2560,
                availableHeight: 1413
            })
            compare(m.upperWidth, 600)
            compare(m.upperHeight, 800)

            m.begin()
            compare(m.dragging, true)
            m.dragTo("bottomRight", 500, 900)
            compare(m.userWidth, 600)
            compare(m.userHeight, 800)
            compare(m.effectiveWidth, 600)
            compare(m.effectiveHeight, 800)
            m.end()
            compare(m.dragging, false)

            m.begin()
            m.dragTo("left", -500, 0)
            compare(m.userWidth, 600)
            compare(m.effectiveWidth, 600)
            m.end()

            m.begin()
            m.dragTo("bottom", 0, -900)
            compare(m.userHeight, 416)
            compare(m.effectiveHeight, 416)
            m.end()
        }

        function test_clamps_to_available_area_data() {
            return [
                { tag: "1366x768@1",   physW: 1366, physH: 768,  scale: 1 },
                { tag: "1366x768@1.5", physW: 1366, physH: 768,  scale: 1.5 },
                { tag: "1366x768@2",   physW: 1366, physH: 768,  scale: 2 },
                { tag: "1920x1080@1",  physW: 1920, physH: 1080, scale: 1 },
                { tag: "1920x1080@1.5",physW: 1920, physH: 1080, scale: 1.5 },
                { tag: "1920x1080@2",  physW: 1920, physH: 1080, scale: 2 }
            ]
        }

        function test_clamps_to_available_area(data) {
            failOnWarning(/.*/)
            const minW = 368
            const minH = 416
            const topOffset = 3
            const pillHeight = 24
            const availW = data.physW / data.scale
            const availH = data.physH / data.scale - topOffset - pillHeight

            const m = createModel({
                minWidth: minW,
                minHeight: minH,
                availableWidth: availW,
                availableHeight: availH
            })
            const wantUpperW = Math.max(minW, Math.min(600, availW))
            const wantUpperH = Math.max(minH, Math.min(800, availH))
            fuzzyCompare(m.upperWidth, wantUpperW, 1e-6)
            fuzzyCompare(m.upperHeight, wantUpperH, 1e-6)
            verify(m.upperWidth >= m.minWidth, "upperWidth must never be below minWidth")
            verify(m.upperHeight >= m.minHeight, "upperHeight must never be below minHeight")
            verify(m.upperWidth <= 600, "upperWidth must not exceed maxWidth")
            verify(m.upperHeight <= 800, "upperHeight must not exceed maxHeight")
            if (availW >= minW)
                verify(m.upperWidth <= availW, "upperWidth must not exceed availableWidth")
            if (availH >= minH)
                verify(m.upperHeight <= availH, "upperHeight must not exceed availableHeight")

            m.begin()
            m.dragTo("bottomRight", 1000, 1000)
            m.end()
            compare(m.effectiveWidth, Math.round(wantUpperW))
            compare(m.effectiveHeight, Math.round(wantUpperH))
            verify(m.effectiveWidth <= 600)
            verify(m.effectiveHeight <= 800)
            if (availW >= minW)
                verify(m.effectiveWidth <= availW)
            if (availH >= minH)
                verify(m.effectiveHeight <= availH)
        }

        function test_never_below_min() {
            failOnWarning(/.*/)
            const m = createModel({
                minWidth: 368,
                minHeight: 416,
                availableWidth: 200,
                availableHeight: 300
            })
            compare(m.upperWidth, 368)
            compare(m.upperHeight, 416)
            compare(m.effectiveWidth, 368)
            compare(m.effectiveHeight, 416)

            m.begin()
            m.dragTo("bottomRight", -100, -100)
            compare(m.userWidth, 368)
            compare(m.userHeight, 416)
            compare(m.effectiveWidth, 368)
            compare(m.effectiveHeight, 416)
            m.dragTo("left", 50, 0)
            compare(m.userWidth, 368)
            compare(m.effectiveWidth, 368)
            m.end()

            m.availableWidth = 0
            m.availableHeight = 0
            compare(m.upperWidth, 368)
            compare(m.upperHeight, 416)
            compare(m.effectiveWidth, 368)
            compare(m.effectiveHeight, 416)

            m.userWidth = 100
            m.userHeight = 100
            compare(m.effectiveWidth, 368)
            compare(m.effectiveHeight, 416)
        }

        function test_symmetric_width() {
            failOnWarning(/.*/)
            const m = createModel({
                minWidth: 368,
                minHeight: 416,
                availableWidth: 1920,
                availableHeight: 1053
            })

            m.begin()
            m.dragTo("right", 10, 0)
            compare(m.userWidth, 388)
            compare(m.effectiveWidth, 388)
            // Single-edge horizontal drag remembers both final dimensions.
            compare(m.userHeight, 416)
            compare(m.effectiveHeight, 416)
            m.end()

            m.begin()
            m.dragTo("left", -10, 0)
            compare(m.userWidth, 408)
            compare(m.effectiveWidth, 408)
            compare(m.userHeight, 416)
            m.end()

            // Switching to a shorter tab keeps the remembered height from the horizontal drag.
            m.minHeight = 220
            compare(m.effectiveWidth, 408)
            compare(m.effectiveHeight, 416)
            m.minHeight = 416

            m.begin()
            m.dragTo("left", 10, 0)
            compare(m.userWidth, 388)
            compare(m.effectiveWidth, 388)
            m.end()

            m.begin()
            m.dragTo("left", 25, 0)
            compare(m.userWidth, 368)
            compare(m.effectiveWidth, 368)
            m.end()

            // dx is total pointer delta since begin(), not incremental
            m.begin()
            m.dragTo("right", 30, 0)
            compare(m.effectiveWidth, 428)
            m.dragTo("right", 10, 0)
            compare(m.effectiveWidth, 388)
            m.end()
        }

        function test_bottom_and_corners() {
            failOnWarning(/.*/)
            const m = createModel({
                minWidth: 368,
                minHeight: 416,
                availableWidth: 1920,
                availableHeight: 1053
            })

            m.begin()
            m.dragTo("bottom", 40, 50)
            // Single-edge vertical drag remembers both final dimensions.
            compare(m.userWidth, 368)
            compare(m.effectiveWidth, 368)
            compare(m.userHeight, 466)
            compare(m.effectiveHeight, 466)
            m.end()

            // Switching to a narrower minWidth keeps the remembered width from the vertical drag.
            m.minWidth = 320
            compare(m.effectiveWidth, 368)
            compare(m.effectiveHeight, 466)
            m.minWidth = 368

            m.begin()
            m.dragTo("bottomRight", 15, 25)
            compare(m.userWidth, 398)
            compare(m.effectiveWidth, 398)
            compare(m.userHeight, 491)
            compare(m.effectiveHeight, 491)
            m.end()

            m.begin()
            m.dragTo("bottomLeft", -20, 30)
            compare(m.userWidth, 438)
            compare(m.effectiveWidth, 438)
            compare(m.userHeight, 521)
            compare(m.effectiveHeight, 521)
            m.end()

            m.begin()
            m.dragTo("bottomLeft", 10, -40)
            compare(m.userWidth, 418)
            compare(m.effectiveWidth, 418)
            compare(m.userHeight, 481)
            compare(m.effectiveHeight, 481)
            m.end()

            // Unknown edges are ignored silently without QWARN
            m.begin()
            m.dragTo("top", 25, 25)
            m.dragTo("topLeft", -25, -25)
            m.dragTo("bogus", 50, 50)
            m.dragTo("", 10, 10)
            m.end()
            compare(m.userWidth, 418)
            compare(m.userHeight, 481)
            compare(m.effectiveWidth, 418)
            compare(m.effectiveHeight, 481)
        }

        function test_ignored_outside_drag() {
            failOnWarning(/.*/)
            const m = createModel({
                minWidth: 368,
                minHeight: 416,
                availableWidth: 1920,
                availableHeight: 1053
            })

            compare(m.dragging, false)
            m.dragTo("right", 50, 0)
            m.dragTo("bottomRight", 50, 50)
            compare(m.userWidth, -1)
            compare(m.userHeight, -1)
            compare(m.effectiveWidth, 368)
            compare(m.effectiveHeight, 416)

            m.begin()
            compare(m.dragging, true)
            m.dragTo("right", 20, 0)
            m.end()
            compare(m.dragging, false)
            compare(m.userWidth, 408)
            compare(m.effectiveWidth, 408)

            m.dragTo("right", 50, 0)
            m.dragTo("bottom", 0, 50)
            m.dragTo("bottomLeft", -50, 50)
            compare(m.userWidth, 408)
            compare(m.userHeight, 416)
            compare(m.effectiveWidth, 408)
            compare(m.effectiveHeight, 416)
        }

        function test_reclamp_on_min_or_available_change_keeps_user_request() {
            failOnWarning(/.*/)
            const m = createModel({
                minWidth: 368,
                minHeight: 416,
                availableWidth: 1920,
                availableHeight: 1053
            })

            m.begin()
            m.dragTo("bottomRight", 90, 200)
            m.end()
            compare(m.userWidth, 548)
            compare(m.userHeight, 616)
            compare(m.effectiveWidth, 548)
            compare(m.effectiveHeight, 616)

            // Available area shrinks below user's request (and width < maxWidth 600)
            m.availableWidth = 480
            m.availableHeight = 500
            compare(m.upperWidth, 480)
            compare(m.upperHeight, 500)
            compare(m.userWidth, 548)
            compare(m.userHeight, 616)
            compare(m.effectiveWidth, 480)
            compare(m.effectiveHeight, 500)

            // Horizontal-only drag while height is screen-clamped must not overwrite userHeight.
            m.begin()
            m.dragTo("right", 10, 0)
            m.end()
            compare(m.userWidth, 480)
            compare(m.userHeight, 616)

            // Restore wider userWidth and verify height restores when space returns.
            m.availableWidth = 1920
            m.availableHeight = 1053
            compare(m.effectiveWidth, 480)
            compare(m.effectiveHeight, 616)
            m.userWidth = 548
            compare(m.effectiveWidth, 548)
            compare(m.effectiveHeight, 616)

            // min grows past user's request
            m.minWidth = 580
            m.minHeight = 650
            compare(m.userWidth, 548)
            compare(m.userHeight, 616)
            compare(m.effectiveWidth, 580)
            compare(m.effectiveHeight, 650)

            // min drops back -> user's requested size comes back
            m.minWidth = 368
            m.minHeight = 416
            compare(m.effectiveWidth, 548)
            compare(m.effectiveHeight, 616)

            // min grows past maxWidth (600) -> min wins, user request preserved
            m.minWidth = 650
            compare(m.upperWidth, 650)
            compare(m.effectiveWidth, 650)
            compare(m.userWidth, 548)
            m.minWidth = 368
            compare(m.effectiveWidth, 548)
        }

        function test_reset_returns_to_min() {
            failOnWarning(/.*/)
            const m = createModel({
                minWidth: 368,
                minHeight: 416,
                availableWidth: 1920,
                availableHeight: 1053
            })

            m.begin()
            m.dragTo("bottomRight", 66, 184)
            m.end()
            compare(m.userWidth, 500)
            compare(m.userHeight, 600)
            compare(m.effectiveWidth, 500)
            compare(m.effectiveHeight, 600)

            m.reset()
            compare(m.userWidth, -1)
            compare(m.userHeight, -1)
            compare(m.effectiveWidth, 368)
            compare(m.effectiveHeight, 416)

            m.minWidth = 400
            m.minHeight = 450
            compare(m.effectiveWidth, 400)
            compare(m.effectiveHeight, 450)
        }

        function test_whole_pixels() {
            failOnWarning(/.*/)
            const m = createModel({
                minWidth: 368,
                minHeight: 416,
                availableWidth: 1920,
                availableHeight: 1053
            })
            const cases = [
                { edge: "right",       dx: 0.1,   dy: 0 },
                { edge: "right",       dx: 0.25,  dy: 0 },
                { edge: "right",       dx: 10.4,  dy: 0 },
                { edge: "left",        dx: -1.33, dy: 0 },
                { edge: "left",        dx: -3.7,  dy: 0 },
                { edge: "bottom",      dx: 0,     dy: 0.3 },
                { edge: "bottom",      dx: 0,     dy: 19.99 },
                { edge: "bottomLeft",  dx: -7.25, dy: 10.6 },
                { edge: "bottomRight", dx: 12.37, dy: 5.42 }
            ]
            for (let i = 0; i < cases.length; ++i) {
                const c = cases[i]
                m.begin()
                m.dragTo(c.edge, c.dx, c.dy)
                m.end()
                compare(m.effectiveWidth, Math.round(m.effectiveWidth),
                    "effectiveWidth must be a whole pixel after " + c.edge + " (" + c.dx + ", " + c.dy + ")")
                compare(m.effectiveHeight, Math.round(m.effectiveHeight),
                    "effectiveHeight must be a whole pixel after " + c.edge + " (" + c.dx + ", " + c.dy + ")")
            }

            m.minWidth = 368.3
            m.minHeight = 416.7
            m.availableWidth = 500.4
            m.availableHeight = 520.6
            m.reset()
            compare(m.effectiveWidth, Math.round(m.effectiveWidth))
            compare(m.effectiveHeight, Math.round(m.effectiveHeight))
            m.begin()
            m.dragTo("bottomRight", 500, 500)
            m.end()
            compare(m.userWidth, Math.round(m.userWidth))
            compare(m.userHeight, Math.round(m.userHeight))
            compare(m.effectiveWidth, Math.round(m.effectiveWidth))
            compare(m.effectiveHeight, Math.round(m.effectiveHeight))
        }

        function test_drag_completed_signal_and_single_edge_persistence() {
            failOnWarning(/.*/)
            const m = createModel({
                minWidth: 368,
                minHeight: 298,
                availableWidth: 1920,
                availableHeight: 1053
            })
            const commits = []
            verify(typeof m.dragCompleted === "function", "AiResizeModel must declare dragCompleted signal")
            m.dragCompleted.connect((w, h) => commits.push({ w: w, h: h }))

            // Stationary click (begin + end with no dragTo) must not lock size or emit dragCompleted.
            m.begin()
            m.end()
            compare(commits.length, 0)
            compare(m.userWidth, -1)
            compare(m.userHeight, -1)

            // Unknown edge drag must not lock size or emit dragCompleted.
            m.begin()
            m.dragTo("top", 20, 20)
            m.end()
            compare(commits.length, 0)
            compare(m.userWidth, -1)
            compare(m.userHeight, -1)

            // Single-edge right drag: no commit during drag, exactly one commit on end() with both ints.
            m.begin()
            m.dragTo("right", 66, 0)
            compare(commits.length, 0, "Must not commit before drag end")
            m.end()
            compare(commits.length, 1)
            compare(commits[0].w, 500)
            compare(commits[0].h, 298)
            compare(m.userWidth, 500)
            compare(m.userHeight, 298)

            // Repeated end() is idempotent and must not double-commit.
            m.end()
            compare(commits.length, 1)

            // Content/min/available changes and reset must never emit dragCompleted.
            m.minHeight = 436
            compare(m.effectiveHeight, 436)
            compare(m.userHeight, 298)
            m.minHeight = 220
            compare(m.effectiveHeight, 298)
            m.availableHeight = 250
            compare(m.effectiveHeight, 250)
            m.availableHeight = 1053
            compare(m.effectiveHeight, 298)
            compare(commits.length, 1)

            // Reset mid-drag must not commit on end().
            m.begin()
            m.reset()
            m.end()
            compare(commits.length, 1)
            compare(m.userWidth, -1)
            compare(m.userHeight, -1)

            // Single-edge bottom drag from natural defaults commits both final dimensions.
            m.minHeight = 298
            m.begin()
            m.dragTo("bottom", 0, 202)
            m.end()
            compare(commits.length, 2)
            compare(commits[1].w, 368)
            compare(commits[1].h, 500)
        }
    }
}
