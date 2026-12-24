# R4: Visual Intelligence in the Rust agent · Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:executing-plans. Steps use checkbox (`- [ ]`) syntax.
>
> - Claude Opus 5.6 writes tests and code in this session (owner's choice while Sonnet's quota is used up).
> - GPT-6.3 Astra (high) reviews this plan before Task 1, and the finished branch before acceptance. If its quota is used up, a Claude Opus 5.6 agent (high) does it (owner, 2026-12-24).
> - Nothing is committed, merged, installed or pushed without the owner's yes.

**Goal:** With the agent installed, Visual Intelligence captures, reads text and QR codes, asks the AI, copies and saves without starting Python, with the same answers and faster.

**Architecture:** One more one-shot subcommand, `macosglass-agent vision …`, as `weather` and `theme` in R3. The resident agent gets no new object, thread or memory: text recognition takes up to 100 MB for a second, which must not happen in a service with `MemoryMax=128M`. The widget finds the program through `Tools1.Program` and falls back to `vi_engine.py`.

**Tech Stack:** as R1-R3. New crates: `png` (read and write), `rqrr` (QR codes, pure Rust), and `libloading`, only in the new crate `agent/tesseract`. The web is asked with the system's `curl`, as for the weather.

**Spec:** [`../specs/2026-12-21-suite-performance-design.md`](../specs/2026-12-21-suite-performance-design.md) (§8 gates, §9 row R4, §12 OCR).

**Measured before (2026-12-24, Python, made-up screens):** `langs` 0.09 s, 36 MB; `analyze` of 1000x300 0.43 s, 62 MB; of a dark 2458x1536 screen 1.35 s, 101 MB, of which the search for QR codes 0.63 s.

**Tried before (throwaway program, 2026-12-24):**
- QR, 288 clean codes of versions 1-20: `rqrr` reads all, Python 216 (it knows versions 1-10 only, and misses 24 of those).
- QR, spoiled codes: Python reads noisy ones that `rqrr` misses, `rqrr` reads scaled and slanted ones that Python misses. **So both are used:** `rqrr` and a port of Python's own decoder, and what either finds counts.
- `fancy-regex` adds 2 MB to a program of 12.5 MB. The five patterns are written by hand and compared with Python on random texts instead.

## Global Constraints

- **TDD for every task (owner's rule):** the test first, seen failing for the stated reason, then the code.
- **Benchmark (owner's rule):** Task 7 measures; both READMEs get the numbers in the same push as the feature.
- Hard rule: features stay the same or better, no crash, no hidden bug, no memory leak.
- Branch `feat/rust-r4` from `main`. Nothing under `plasmoids/island`, `island-ai/` or `continuity/` changes.
- `vi_engine.py`, `qr_decoder.py` and `scripts/visual-intelligence.sh` stay unchanged until R8. `tests/visualintelligence/test_secret_transport.py` passes **unchanged**.
- **Secrets (key, prompt, screen text, copied text) never reach a command line, an environment variable, a DataSource name, an error message or a log.** They come in the request file, which is deleted when read, and go to other programs on their standard input or in a file of mode 0600 in the private runtime directory, deleted right after.
- Lints of the agent's crate stay: `unsafe_code = "forbid"`, no `unwrap`, `expect` or indexing outside tests. `agent/tesseract` alone allows `unsafe`, with the reason written at each block; its interface is safe.
- Everything is bounded: a picture ≤ 178,956,970 pixels (as Pillow), a request file ≤ 16 MiB, an answer of an AI ≤ 4 MiB, each program with a limit.
- Tests never touch the owner's session: private buses, temporary `HOME` and runtime directories, stub programs in `PATH`, no network but 127.0.0.1. Test pictures are drawn, never captured.
- Temporary files are deleted right after use.

## Review Focus

1. **Text in the request that looks like an option of `curl`** (a key or address with a quote, a backslash or a line break): it stays data; a line break in an address, model or key is refused. Task 5 `an_address_cannot_add_options`.
2. **The program is older than the widget, or cannot do it** (no `curl`, no PNG): it ends with 2 *before* it reads the request or writes a file, and Python does the work. Task 5 `without_curl_the_request_stays`, Task 6 `test_older_program`.
3. **A picture that is broken, huge or cut off:** an error message, no crash and no gigabytes. Task 1 `refuses_bad_pictures`, Task 4 `analyze_of_a_broken_picture`.
4. **Text without Latin letters, half an emoji, or an empty clipboard:** as Python. Task 3 `entities_as_python`, Task 4 `half_an_emoji`.
5. **The user cancels a region or the widget goes away in the middle:** nothing stays running, no name stays taken. Task 4 `cancelled_region`, Task 6 `test_widget_removed_during_a_request_frees_its_name` with the program.

## Contract

`macosglass-agent vision …`: one line of JSON with the fields of the Python call, exit 0 also for `"ok": false`.

| `macosglass-agent vision …` | `vi_engine.py …` |
|---|---|
| `capture --mode MODE` | the same |
| `analyze --image FILE [--crop-norm X,Y,W,H] [--lang LANGS]` | the same |
| `ask --request-file FILE` | the same |
| `copy-text --request-file FILE` | the same |
| `copy-image --image FILE`, `save-image --image FILE` | the same |
| `langs` | the same |

**Exit code 2 means: nothing was done**, as in R3: wrong arguments, `ask` without `curl`, `analyze` of a file that is no PNG.

**Intended differences:**
1. More QR codes are found (versions up to 40, slanted, scaled). `zbarimg` is used as before when installed; the optional Python modules `zxingcpp`, `pyzbar` and `cv2` are not.
2. A tool that hangs gives `"ok": false` with a message; Python ended with a traceback and no answer.
3. The words of a failed connection are those of `curl`.
4. `~` at the start of `--image` is not expanded (the widget never sends one).
5. Redirects of an AI's server are not followed (Python repeated the request as GET, without its body).
6. `OLLAMA_HOST` without `http://` works, and without a port it is 11434 (Python failed).
7. `HTTP_PROXY` in capitals is not used for `http://` addresses, and `ALL_PROXY` is: the rules of `curl`.
8. A gray picture with 16 bits keeps its light and dark (Pillow makes nearly all of it white).
9. A question about a picture that is no PNG, taken by Python from the clipboard and not cut, gives an error.
10. `rqrr` is left after 3 s, and a strip that is hundreds of times as long as wide is not enlarged for the search of codes.

**Changed after the review:** the body for `curl` is a file without a name in memory (`memfd`), not a file `ask-*.ini` in the private directory; only `capture` deletes old files; the whole program ends within a second when its parent has gone; a picture in the clipboard that is no PNG ends with 2.

## Files

- `agent/tesseract/{Cargo.toml,src/lib.rs}`: loads `libtesseract` at run time; `Library::open() -> Option<Library>`, `Library::read(&self, tessdata: &Path, langs: &str, gray: &[u8], width: usize, height: usize) -> Option<String>`.
- `agent/src/vision/mod.rs`: arguments, `langs`, directories, pruning, the request file. `run(&[String]) -> Option<(Value, bool)>`.
- `agent/src/vision/picture.rs`: PNG in and out, gray, crop, size, contrast, exactly as Pillow.
- `agent/src/vision/qr.rs` (`rqrr`, `zbarimg`, joining, kinds of payload) and `agent/src/vision/qr_scan.rs` (port of the built-in decoder).
- `agent/src/vision/ocr.rs`, `agent/src/vision/entities.rs`, `agent/src/vision/actions.rs` (capture, copy, save), `agent/src/vision/ask.rs`.
- `agent/tests/vision.rs`, `agent/tests/vision_ask.rs`, `tests/agent/r4_parity.py`, `tests/visualintelligence/test_agent_transport.py`, `tests/bench/test_r4.sh`.
- `agent/src/vision/child.rs`.
- Changed: `agent/Cargo.toml`, `agent/src/main.rs` (help, name), `VisualIntelligenceController.qml`, `scripts/setup-agent.sh` (help text), READMEs, CHANGELOG, the spec's status.

---

### Task 1: Pictures as Pillow makes them

**Interfaces:** Produces `Picture { width, height, channels: 1..=4, pixels: Vec<u8> }`, `Picture::read(&Path) -> Result<Picture, ReadError>` with `ReadError::{NotPng, Bad(String)}`, `size_of(&Path) -> Result<(u32, u32), String>` (header only), `write(&self, &Path) -> Result<(), String>`, `crop(x0, y0, x1, y1) -> Picture`, `rgb() -> Picture`, `fit(&self, longest: usize) -> Picture`; `Gray { width, height, pixels }` with `gray(&Picture)`, `scaled_smooth(times)`, `scaled_plain(times)`, `padded(border, value)`, `inverted()`, `histogram() -> [u64; 256]`, `auto_contrast()`.

- [x] Tests, compared byte for byte with Pillow on drawn pictures (RGB, RGBA, gray, palette, 16 bit; odd sizes from 9x9): `gray_as_pillow`, `enlarged_as_pillow` (LANCZOS x2 and x3), `contrast_as_pillow` (`cutoff=1`, also of one colour), `crop_written_and_read_again`, `refuses_bad_pictures` (cut off, a header of 60000x60000, a text file is `NotPng`).
- [x] Seen failing: the module is missing.
- [x] Code. Gray is `(19595 R + 38470 G + 7471 B + 32768) >> 16`; enlarging uses Pillow's two passes with weights of 22 bits.
- [x] Green.

### Task 2: QR codes

**Interfaces:** Consumes `Gray`. Produces `qr::codes(&Picture, &Path) -> Vec<Value>`, `qr::kind(&str) -> Value`, `qr::clean(&str) -> &str`, `qr_scan::scan(&Gray) -> Vec<String>`.

- [x] Tests: `kinds_as_python` (addresses, Wi-Fi with escapes, hidden and open networks, mail, phone, one-time codes, text); `reads_every_size` (versions 1-10 and 14, 20, each level, inverted, without a margin); `reads_spoiled_codes` (noise, slanted, scaled: all that Python reads and all that `rqrr` reads); `two_codes_at_once`; `a_page_without_a_code`; `damaged_block_is_repaired`; `with_zbarimg` (stub). Codes are drawn by the dev-dependency `qrcode`.
- [x] Seen failing, then `rqrr` on the gray picture and its negative, then the port with Python's thresholds (0, -24, +24; it stops at the first that finds something), then green. As in Python, `zbarimg` comes first, and the others run only when it found nothing. NUL, CR, LF and spaces at the ends go before doubles are removed: one code must stay one hit, else `autoOpenSingleQrUrl` stops working. A panic in `rqrr` counts as "found nothing" (`catch_unwind`), with a test through a stand-in.

### Task 3: Text and what is in it

**Interfaces:** Produces `ocr::languages() -> (Option<PathBuf>, Vec<String>)`, `ocr::read(&Picture, &str) -> Reading { text, backend, lang }`, `entities::of(&str) -> Vec<Value>`.

- [x] Tests: `languages_as_python` (several directories, `osd`, none), `language_choice_as_python` (`vie+eng` with one missing, unknown), `reads_as_python` (light, dark, small and empty pictures: same text, backend and language), `without_the_library` (`tesseract` as a stub gets the picture; none gives `unavailable`), `entities_as_python` (fixed examples and 3,000 random texts in one Python process, joined from pieces such as `https://`, `HTTP://`, `a@b.co`, `/home/x`, `#12abEF`, `+84`, dates and brackets, with letters, `đ`, full-width digits, line breaks, a non-breaking space and `\x1c`, which Python counts as space; the test counts that each of the five kinds occurs at least 100 times).
- [x] Seen failing, code, green. The library is opened as `libtesseract.so.5.5`, `.so.5`, `.so`.

### Task 4: Capture, copy, save, analyze

**Programs** are run by a runner of its own (`agent/src/vision/child.rs`): `tool.rs` gives no standard input, returns text and drops errors. It writes the input and reads both outputs at the same time, keeps bytes as they are, and takes a closed input for no error. When the program has ended, whatever still holds its outputs is waited for no longer than 200 ms and is left alone (`wl-copy` stays in the background). While it waits it looks every 200 ms whether the own parent (`parent_id()`) has changed: then the widget is gone, the child is stopped, files are deleted, and the subcommand ends.

- [x] Tests of the runner: `more_than_a_pipe_each_way` (3 MiB in and out at once), `a_program_that_does_not_read`, `a_child_that_stays_holds_nothing_up`, `a_limit_stops_it`, `the_parent_goes` (the shell is killed: child gone, file gone).

**Interfaces:** Consumes Tasks 1-3. Produces `vision::run`, `request::read(&Path) -> Option<Map>`, `child::run(Job) -> Result<Ended, String>` with `Job { program, arguments, input: Vec<u8>, limit, largest_output }` and `Ended { code: Option<i32>, output: Vec<u8>, errors: Vec<u8> }`.

- [x] Tests, each against Python with the same stubs: `capture_modes` (flags of `spectacle`; `monitor` falls back to `-f`), `cancelled_region`, `clipboard_picture`, `without_tools`, `prunes_old_files`, `runtime_directory_is_private`, `clipboard_picture_over_1_mib`, `copy_text_on_standard_input`, `copy_falls_back_when_wl_copy_fails`, `copy_through_klipper` (private bus), `half_an_emoji`, `copy_and_save_picture` (name in local time with `TZ` set, content and time of the file), `analyze_as_python` (whole, cut out, cuts outside the picture, half of an odd width, a picture under 8 pixels, wrong numbers), `analyze_of_a_broken_picture`, `wrong_arguments_do_nothing` (2, and the request file is still there), `the_request_is_deleted`, `a_damaged_request`.
- [x] Seen failing, code, green. Python rounds halves to even: `round_ties_even`. The local time comes from `TZ` or `/etc/localtime` through `TimeZone::tzif`, as in `zones.rs`.

### Task 5: Ask the AI

- [x] Tests against a web server on 127.0.0.1 and stub programs that write down their arguments, environment and input: `gemini_openai_ollama_as_python` (same path, headers that matter and body; same answer; for Gemini, whose address is fixed, a stub `curl` puts the test server's address into the configuration and calls the real one), `choice_of_the_provider` (`auto` with each key, a running Ollama, the programs, nothing), `keys_of_the_settings_win`, `programs_get_the_prompt_on_standard_input`, `an_error_of_the_server` (`API HTTP 429: …`, 260 characters), `an_odd_answer`, `an_answer_too_long`, `a_server_that_hangs` (accepts and is silent; does not even accept), `a_body_over_1_mib` (at once, also when the server ignores `Expect`), `an_address_cannot_add_options` (line breaks, quotes, `[1-3]`, `{a,b}`, a single `[`), `only_the_web` (`file://`), `no_secret_in_any_argument_or_file` (also after an error), `without_curl_the_request_stays`, `sandbox_as_python`, `large_picture_is_made_smaller` (longest side 1600).
- [x] Seen failing, code, green. `curl -q --config -`: address and key in the configuration on its standard input, the body in a file of mode 0600 named `ask-*.ini`, so that the pruning of both programs knows it. `--speed-limit 1 --speed-time 25` (Ollama 35) stands for Python's limit without data, `connect-timeout` is the same, since the speed counts only once connected, and `--max-time 180` ends every request. Also `globoff`, `proto = "=http,https"`, `header = "Expect:"`, no redirects. An error text of `curl` that contains the address or the key is not passed on.

### Task 6: The widget

- [x] Tests: `tests/visualintelligence/test_secret_transport.py` unchanged; `test_agent_transport.py` runs its engine and widget tests with the program (a fake agent on a private bus gives `Program`), and `test_older_program` (a program that ends with 2: Python answers, once), `test_program_is_gone`, `test_agent_comes_later` (also while a request runs: both texts arrive), `test_no_python_is_started` (after the link is ready).
- [x] Seen failing, then `VisualIntelligenceController.qml`: an `AgentLink` for `Tools1`, commands from `AgentCommand.build` with the slot at the end, Only `langs` waits until it is known whether there is an agent; every other request starts at once, with Python if the agent is not known yet (else a request is lost with its widget, and the unchanged tests fail). Slots are counted on the Python part of the command, which both forms contain, so one request file never belongs to two requests (changed while building; planned were the names `-a-` and `-p-`). `slotName` removes both mentions of the request file and keeps no state, since it also runs while the widget is taken down.
- [x] Green, with `tests/qml/check_command_names.sh` and all QML tests in both styles.

### Task 7: Parity, benchmark, documents, review

- [x] `tests/agent/r4_parity.py PROGRAM`: Python and the program side by side on drawn pictures of 9 sizes, QR codes and requests; every difference is listed; only the intended ones may remain.
- [x] `tests/agent/r4_parity.py PROGRAM --time`: time and peak memory of `langs`, `analyze` (small, dark screen, code) and `copy-text`, 5 runs each, median, both programs; about half a minute.
- [x] Leak gate: 300 readings of a small picture through `agent/tesseract` in one process; resident memory does not grow after the first 50. **Exception from spec §8.3, recorded:** no `dhat` test, since every subcommand ends after one answer; `cargo-deny` is not set up in this repository and comes with R8.
- [x] `tests/bench/test_r4.sh PROGRAM OLD_PROGRAM`: private Plasma sessions with the widget and the agent, an older agent, and none: opens, analyses, copies, no Python started with the agent.
- [x] READMEs (benchmark, size), CHANGELOG, spec status, `setup-agent.sh` help.
- [x] All Rust tests, clippy, fmt, all QML and Python tests; review of the branch; fixes; then ask the owner about commit, merge and installation.
