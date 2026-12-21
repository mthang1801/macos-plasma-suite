# Island AI tab: resizable window and spec-exact UI · Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task by task. Steps use checkbox (`- [ ]`) syntax for tracking. In this repository the plan runs through the existing orchestration: Gemini Helium xhigh writes the RED test and the code, Gemini Neon xhigh reviews and debugs, and Claude confirms RED and GREEN, runs KVM and commits.

**Goal:** Let the user drag the AI tab of the Dynamic Island between its current size and 600 × 800 px, draw the panel exactly as the `#agent-panel` mockup in the spec, and prove that repeated use and resizing do not leak memory.

**Architecture:** A small pure geometry model (`AiResizeModel.qml`) clamps the requested size. IslandMorphWindow (LayerShell) gets drag handles that drive the model on the AI tab only. IslandPopup uses Plasma's own popup resizing through `Layout.minimum*/maximum*` hints. TrialChat and AgentPanel are restyled to the mockup's tokens, order and copy. The cycle harness gains a resize phase. Its verdict judges leaks (slope and plateau of `Private_Dirty`) and reports the absolute level for information.

**Tech Stack:** Qt 6.10 Quick and Controls (Breeze), Plasma 6.7.6 plasmoid, `org.kde.layershell`, qmltestrunner (offscreen, Basic/Fusion × 1, 1.5, 2), bash KVM harness in `island-ai/tests/agyvm/kde/cycles/`.

**Spec:** `docs/specs/2026-12-16-island-ai.html`: `#agent-panel` (mockup markup and `.ap-*` CSS), `#activation`, `#budget` (section 06), the P0.5N.1 notes on height and contrast.

## Decisions made from your request (please confirm)

1. **Minimum size = the current expanded island for the AI tab.** Width `clampedExpandedWidth` (popup width 348 px plus `2 × paddingMenu + 8` = 368 px today). Height = the island's expanded height when the AI tab opens today (tab bar plus the 350 px Quick Chat cap plus 28 px). It is computed at runtime, not hard-coded, and it is also the default size. The 68 × 24 pill is not used as a minimum, because the composer and header do not fit in it.
2. **Maximum = 600 × 800 logical px**, further limited by the screen's available area below the island. On a 1366 × 768 screen the height stops at what fits.
3. **The top edge stays attached to the pill.** Handles: left, right, bottom and the two bottom corners. The width grows symmetrically, so the window stays centred under the pill, and shifts only when it would cross a screen edge.
4. **The size is remembered in RAM** while plasmashell runs, and reset after Plasma restarts. Persisting it would need a new plasmoid setting, which the spec does not define.
5. **Memory: allow more than today's level, forbid leaks.** "Chống cho phép memory vượt trần so với hiện tại nhưng chống memory leak" is read as: the absolute level may exceed the 10 MiB Quick Chat budget, which then becomes informational. The 20 MiB warning stays a warning. A run fails only on growth: a windowed slope above 128 KiB/cycle, or growth in the last ten cycles. The spec's section 06 is updated to record this decision.
6. **Spec glyphs come back:** `✦`, `＋` (U+FF0B) and `↑`. N.4 replaced them to save about 2.3 MiB of CJK fallback font. The spec draws them, and decision 5 allows the cost.

## Global Constraints

- Mockup tokens, dark (default): `--bg:#191e27 --fg:#f5f7fc --sub:#c4cedf --card:#272f3c --accent:#96e8da --line:#8492a6`.
- Mockup tokens, light: `--bg:#f8fafc --fg:#182230 --sub:#425267 --card:#e6ecf4 --accent:#006351 --line:#68768a`.
- Panel: three rows (header / transcript `minmax(0,1fr)` / composer), border 1 px `--line`, radius 18, padding 14, row gap 10, font 14 px with line height 1.5, long words wrap anywhere.
- Header: `✦ Island AI` bold 16 px in `--fg` on the left. Then `Lịch sử`, `＋ Cuộc mới` and `⚙` in `--sub`, gap 12.
- Question: `--card` background, radius 14 14 3 14 (bottom-right square), right-aligned, max 85 % width, 9 × 12 padding, 12 px below.
- Assistant label: `✦ Gemini` in `--accent`.
- Composer: `--card`, border 1 px `--line`, radius 14, padding 10 × 12, placeholder `Nhập câu hỏi tiếp theo…` in `--sub`. The tools row sits inside the composer, 16 px below the text, font 13 px, in this order: `＋` (18 px), `✦ Hydrogen · Medium ▾` (elides), `Ask Review ▾`, `↑` (a 26 px accent circle with `--bg` text, right-aligned).
- Below 400 px width: padding 10, header gap 6, title 14 px, tools on one line with gap 5. Below 260 px: hide `⚙`, composer padding 8, tools gap 4.
- Contrast: text ≥ 4.5:1 and borders ≥ 3:1 on both palettes (P0.5N.1).
- Keep the five existing modules (Play, Live, Privacy, Timer, Shelf) at their current size.
- No D-Bus, Go or agy start from opening, resizing or switching tabs (`#activation`).
- The AI tab exists only in the VM trial staging (`prep-cycles` patches). Nothing is added to the suite installer.
- Agents never commit or push and never run `rm -rf`. No paid credits.

## Review Focus

1. **Small or HiDPI screens:** at 1366 × 768 or scale 1.5/2, the maximum stops at the available area and the window never covers the panel or goes off-screen. Owned by Task 4 (`test_clamps_to_available_area`).
2. **Resize while streaming:** the transcript keeps following the tail if it was at the end, keeps its anchor otherwise, and the layout timer does not loop. Owned by Task 5 (`test_resize_during_stream_keeps_anchor`).
3. **Leaving and returning to the AI tab:** the other tabs open at their old size, and AI comes back at the user's size. Owned by Task 5 (`test_other_tabs_keep_size`).
4. **Vietnamese text at the minimum width:** long words and combining marks wrap without clipping, and the model chip elides first. Owned by Task 2 (`test_min_width_wraps_vietnamese`).
5. **IME composition during a drag:** the composer keeps focus and the preedit text. Owned by Task 5 (`test_drag_keeps_composer_focus`).

---

### Task 1: Panel frame, palette and header from the mockup

**Files:**
- Modify: `island-ai/tests/agyvm/kde/interactive/TrialChat.qml` (theme object, frame, header row)
- Modify: `island-ai/tests/agyvm/kde/interactive/tst_AgentFootprint.qml` (drop the ban on `✦ ＋ ↑`, keep the instantiation scan)
- Test: `island-ai/tests/agyvm/kde/interactive/tst_SpecLayout.qml` (new)

**Interfaces:**
- Produces: `TrialChat.theme` with exactly `bg, fg, sub, card, accent, line` (plus `accentText` = `bg`) for `dark` and light. `AgentPanel.colors` keeps receiving `theme`.
- Produces: `objectName`s `aiHeaderTitle`, `aiHeaderHistory`, `aiHeaderNew`, `aiHeaderSettings`, `aiFrame`.

- [ ] **Step 1: Write the failing test** `tst_SpecLayout.qml::test_header_and_palette` (data rows dark/light). Assertions:
  - the frame has radius 18, border 1 and padding 14 at width ≥ 400;
  - the title text is `✦ Island AI`, bold, 16 px, colour `fg`;
  - history/new/settings read `Lịch sử`, `＋ Cuộc mới`, `⚙` in `sub`, in that x order;
  - the theme hex values equal the Global Constraints;
  - contrast is ≥ 4.5 for `fg`/`sub` on `bg` and ≥ 3.0 for `line`.
- [ ] **Step 2: Run it and confirm it fails.** Run `cd $D && TEST_DIR=<private> STYLE=Basic SCALE=1 ./test` with the five current tst files plus the new one. Expected: FAIL on the title text and the hex values.
- [ ] **Step 3: Implement the header and palette.** The trial-only items move:
  - the `n/5 · state` status, `Thử lại` and `Thoát` go into a menu opened by `⚙`; `Đăng xuất` is the spec's logout;
  - `＋ Cuộc mới` triggers the existing `dispatch("reset")` and is enabled when the current `reset` button would be;
  - `Lịch sử` is disabled with `Accessible.description: "Chưa có trong bản thử"`.
- [ ] **Step 4: Run all six configs and confirm they pass.** Expected: all tst files pass with 0 failed.
- [ ] **Step 5: Commit.** Message: `feat(island-ai): draw the AI panel frame and header from the mockup`.

### Task 2: Composer and tools row from the mockup

**Files:**
- Modify: `TrialChat.qml` (composer block, footer row, note line)
- Test: `tst_SpecLayout.qml`

**Interfaces:**
- Consumes: `theme` from Task 1.
- Produces: `objectName`s `aiComposer`, `aiAttach`, `aiModelChip`, `aiReviewMode`, `aiSend`.

- [ ] **Step 1: Write the failing tests.**
  - `test_composer_matches_mockup`:
    - the placeholder is `Nhập câu hỏi tiếp theo…`;
    - the tools row is a child of the composer frame, sits 16 px below the text area and uses 13 px text;
    - the x order is attach < model < review < send;
    - attach reads `＋` at 18 px, the model chip reads `✦ Hydrogen · Medium ▾` (model name from `chat.modelName`), review reads `Ask Review ▾`;
    - send reads `↑` and is a 26 × 26 circle filled with `accent`; while streaming it shows the stop state with the accessible name `Dừng`.
  - `test_breakpoints`: at width 399 the padding is 10, the header gap 6, the title 14 px and the tools stay on one line.
  - `test_min_width_wraps_vietnamese`: at the minimum width, a 300-character NFD Vietnamese reply wraps with no horizontal overflow, and the model chip elides while the other tools stay whole.
- [ ] **Step 2: Run them and confirm they fail** on the placeholder and the send glyph.
- [ ] **Step 3: Implement.** The bottom note line is removed, because the mockup draws nothing under the composer. `chat.note` and protocol errors appear as a notice row at the end of the transcript; AgentPanel already has a notice delegate. Enter sends and Shift+Enter adds a new line, as today.
- [ ] **Step 4: Run all six configs and confirm they pass.** Also run `tst_TrialReplyShape` and `tst_DbusReplyLifecycle`: the error notice now lives in the transcript, so update their lookups by `objectName`, never by removing assertions.
- [ ] **Step 5: Commit.** Message: `feat(island-ai): match the composer and tools row to the mockup`.

### Task 3: Transcript rows from the mockup

**Files:**
- Modify: `island-ai/tests/agyvm/kde/interactive/AgentPanel.qml` (user row, assistant label, card colours)
- Test: `tst_SpecLayout.qml`

**Interfaces:**
- Consumes: `colors.card`, `colors.accent`, `colors.sub` from Task 1.

- [ ] **Step 1: Write the failing test** `test_rows_match_mockup`:
  - the user row is right-aligned, at most 85 % of the transcript width, filled with `card`, with corner radii 14/14/3/14 (the bottom-right corner drawn square) and 9 × 12 padding;
  - the assistant label is `✦ Gemini` in `accent`;
  - code, diff and table blocks keep their copy buttons and selectable text.
- [ ] **Step 2: Run it and confirm it fails** on the label and the corner shape.
- [ ] **Step 3: Implement.** Use one Rectangle with radius 14 plus a 3 px-radius corner patch; avoid Shape/Canvas, which costs more memory. Keep the DelegateChooser structure from N.4.
- [ ] **Step 4: Run all six configs and confirm they pass.**
- [ ] **Step 5: Visual check.** Render the spec mockup (Firefox headless, 550 px, dark and light) and TrialChat at the same size with the same fake text through `grabToImage`. Save both pairs to `island-ai/tests/agyvm/kde/interactive/shots/`. Neon compares them and lists every visible difference; each difference is fixed or justified in the README.
- [ ] **Step 6: Commit.** Message: `feat(island-ai): draw transcript rows as in the mockup`.

### Task 4: Geometry model

**Files:**
- Create: `plasmoids/island/contents/ui/AiResizeModel.qml`
- Test: `island-ai/tests/agyvm/kde/interactive/tst_AiResizeModel.qml`

**Interfaces:**
- Produces: `AiResizeModel { minWidth; minHeight; maxWidth: 600; maxHeight: 800; availableWidth; availableHeight; userWidth; userHeight; readonly effectiveWidth; readonly effectiveHeight; function begin(); function dragTo(edge: string, dx: real, dy: real); function end(); function reset() }`. `edge` is one of `left`, `right`, `bottom`, `bottomLeft`, `bottomRight`. `left` and `right` change the width by `2·|dx|`, which keeps the window centred.

- [ ] **Step 1: Write the failing tests.**
  - `test_defaults_to_min`;
  - `test_clamps_to_600x800`;
  - `test_clamps_to_available_area` (rows for 1366 × 768 and 1920 × 1080 at scale 1, 1.5 and 2);
  - `test_never_below_min` (also when the available area is smaller than the minimum: the minimum wins and the window scrolls);
  - `test_symmetric_width`;
  - `test_reset_returns_to_min`.
- [ ] **Step 2: Run them and confirm they fail** (the component does not exist).
- [ ] **Step 3: Implement** with pure arithmetic: no timers and no bindings to window objects.
- [ ] **Step 4: Run all six configs and confirm they pass.**
- [ ] **Step 5: Commit.** Message: `feat(island): add a clamped resize model for the AI tab`.

### Task 5: Drag handles in IslandMorphWindow and resizing in IslandPopup

**Files:**
- Modify: `plasmoids/island/contents/ui/IslandMorphWindow.qml`, `plasmoids/island/contents/ui/IslandPopup.qml`, `plasmoids/island/contents/ui/main.qml` (popup `Layout` hints)
- Modify: `island-ai/tests/agyvm/kde/cycles/prep-cycles` (stage `AiResizeModel.qml`; the AI tab uses the model's size instead of `clampedPopupWidth`)
- Test: `island-ai/tests/agyvm/kde/interactive/tst_AiResizeHost.qml` (loads a stub host with the same handle component, because `org.kde.layershell` is not available offscreen)

**Interfaces:**
- Consumes: `AiResizeModel` (Task 4).
- Produces: `AiResizeHandles.qml` (new, in `plasmoids/island/contents/ui/`): `{ model: AiResizeModel; active: bool }`. It holds five `DragHandler`s with the matching resize cursors and an 8 px hit area outside the content.

- [ ] **Step 1: Write the failing tests.**
  - `test_drag_right_grows_both_sides`;
  - `test_drag_bottom_grows_height`;
  - `test_handles_inactive_on_other_tabs`;
  - `test_other_tabs_keep_size`;
  - `test_resize_during_stream_keeps_anchor` (with a TrialChat smoke stream);
  - `test_drag_keeps_composer_focus`;
  - `test_one_geometry_commit_per_frame` (at most one window size change per frame while dragging).
- [ ] **Step 2: Run them and confirm they fail.**
- [ ] **Step 3: Implement.**
  - **Morph window:** while the AI tab is shown, `clampedExpandedWidth` and `targetExpandedHeight` come from the model. The width and height `Behavior`s are disabled during a drag; the open/close morph animations stay. Size changes are coalesced to one per frame with `frameSwapped`. `anchorLeftX` is recomputed from the pill centre and clamped to the screen. The model resets when the screen changes.
  - **Popup:** while the AI tab is shown, `fullRepresentation` sets `Layout.minimumWidth/Height` from the model's minimum and `Layout.maximumWidth/Height` from its maximum. Plasma's popup handles the drag. The current auto-grow block at lines 377–379 is skipped for the AI tab.
- [ ] **Step 4: Run all six configs and confirm they pass**, together with the existing `tst_TrialGeometry.qml`.
- [ ] **Step 5: KVM smoke.** A QA hook in `qa-cycles` sets the size to the minimum, then 600 × 800, then 480 × 600, and screenshots each. Expected: the window stays under the pill, nothing is clipped, and the Timer tab keeps its size.
- [ ] **Step 6: Commit.** Message: `feat(island): let the AI tab be resized up to 600 × 800`.

### Task 6: Leak verdict with a resize phase, and documentation

**Files:**
- Modify: `island-ai/tests/agyvm/kde/cycles/{qa-cycles,guest-cycles,cycles-verdict,README.md}`
- Modify: `island-ai/README.md` (new P0.5N.5 section; correct the N.4 claim that relied on PSS)
- Modify: `docs/specs/2026-12-16-island-ai.html`: `#agent-panel` (resizable 600 × 800 window), `#budget` (decision of 21.12.2026: leak criteria are binding, the Quick Chat level is informational), `#p05n4` (correct the PSS reading)

**Interfaces:**
- Consumes: the QA size hook from Task 5.

- [ ] **Step 1: Write the failing verdict fixtures** under `cycles/testdata/`. `leak.status` grows by 300 KiB/cycle and must FAIL. `plateau-high.status` reaches +18 MiB, then stays flat, and must PASS with `WARN_LEVEL` absent. `plateau-over-warn.status` sits at +22 MiB flat and must PASS with `WARN_LEVEL=over_20480`. A `cycles/verdict_test.sh` script runs `cycles-verdict` on each fixture and compares the verdict line.
- [ ] **Step 2: Run it and confirm it fails**, because the current verdict fails on the 10 MiB level.
- [ ] **Step 3: Implement.**
  - **Verdict:** judge `Private_Dirty` on two rules: the slope over cycles N/2..N is ≤ 128 KiB/cycle, and the slope over the last 10 cycles is ≤ 128 KiB/cycle. Print `level_delta_kib`, plus `WARN_LEVEL` above 20480. Pollers at collapse must be 0.
  - **Resize phase:** each cycle, after streaming, resizes to the minimum, then 600 × 800, then the minimum, five times.
- [ ] **Step 4: Run** `cycles/verdict_test.sh`, then `bash -n` on every script. Expected: all fixtures match.
- [ ] **Step 5: Acceptance in KVM.** Three runs of 40 cycles each, with the resize phase, on morph and on popup. Expected: every run PASSes the leak rules. Record the median `level_delta_kib` and the peak per view. Take light and dark screenshots at the minimum and maximum sizes.
- [ ] **Step 6: Commit and push.** Message: `test(island-ai): judge leaks with a resize phase and document the AI tab UX`.
