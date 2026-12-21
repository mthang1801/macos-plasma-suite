#!/usr/bin/env python3
"""User-space capture, local OCR, QR detection, entity extraction, and Ask AI helper."""

from __future__ import annotations

import argparse
import base64
import ctypes
import datetime
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

from PIL import Image, ImageOps

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
if SCRIPT_DIR not in sys.path:
    sys.path.insert(0, SCRIPT_DIR)

import qr_decoder  # noqa: E402

_TEMP_TTL_SEC = 900  # 15 minutes
_URL_RE = re.compile(r"https?://[^\s<>\"')]+", re.I)
_EMAIL_RE = re.compile(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b")
_HEX_COLOR_RE = re.compile(r"#[0-9A-Fa-f]{6}\b")
_PATH_RE = re.compile(r"(?:^|[\s(])(/(?:home|usr|etc|var|opt|tmp|[A-Za-z0-9._-]+)(?:/[A-Za-z0-9._-]+)+)")
_PHONE_RE = re.compile(r"(?<!\d)(?:\+\d{1,3}[\s.-]?)?(?:\(?\d{2,4}\)?[\s.-]?)?\d{3,4}[\s.-]?\d{3,4}(?!\d)")


def is_sandbox() -> bool:
    val = os.environ.get("MACOS_GLASS_SANDBOX", "").strip().lower()
    return val in ("1", "true", "yes")


def runtime_dir() -> Path:
    base = os.environ.get("XDG_RUNTIME_DIR") or f"/tmp/macos-vi-{os.getuid()}"
    p = Path(base) / "macos-visual-intelligence"
    p.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(p, 0o700)
    except Exception:
        pass
    return p


def prune_temp_files(work_dir: Path) -> None:
    now = time.time()
    try:
        for child in work_dir.iterdir():
            # .ini: a request left behind because the engine never started
            if child.is_file() and child.suffix.lower() in (".png", ".jpg", ".webp", ".ini"):
                try:
                    if (now - child.stat().st_mtime) > _TEMP_TTL_SEC:
                        child.unlink(missing_ok=True)
                except Exception:
                    pass
    except Exception:
        pass


def read_request(path: str) -> dict[str, str]:
    """Read and delete the one-shot file the widget wrote (storeRequest in VisualIntelligenceController.qml).

    The AI key, prompts and screen text arrive here because any user can read a command line.
    """
    src = Path(path)
    try:
        lines = src.read_text(encoding="ascii").splitlines()
    finally:
        src.unlink(missing_ok=True)
    for line in lines:
        if line.startswith("request="):
            fields = json.loads(urllib.parse.unquote(line.removeprefix("request=")))
            # Half an emoji (a lone surrogate) could not be encoded later on.
            return {k: str(v).encode("utf-16", "surrogatepass").decode("utf-16", "replace") for k, v in fields.items()}
    raise ValueError("no request in file")


def discover_tessdata_dirs() -> list[Path]:
    data_home = Path(os.environ.get("XDG_DATA_HOME") or (Path.home() / ".local" / "share"))
    candidates = [
        data_home / "macos-plasma-suite" / "tessdata",
        data_home / "tessdata",
        Path("/usr/share/tesseract/tessdata"),
        Path("/usr/share/tessdata"),
        Path("/usr/local/share/tessdata"),
    ]
    return [p for p in candidates if p.is_dir()]


def available_ocr_langs() -> tuple[str | None, list[str]]:
    langs: list[str] = []
    seen: set[str] = set()
    primary_dir: str | None = None
    for d in discover_tessdata_dirs():
        found_here = sorted(f.stem for f in d.glob("*.traineddata") if f.is_file())
        if found_here and primary_dir is None:
            primary_dir = str(d)
        for lang in found_here:
            if lang not in seen and lang != "osd":
                seen.add(lang)
                langs.append(lang)
    return primary_dir, langs


def resolve_ocr_lang(requested: str) -> tuple[str | None, str]:
    tess_dir, avail = available_ocr_langs()
    if not avail:
        return tess_dir, "eng"
    req_parts = [p.strip() for p in str(requested or "eng").split("+") if p.strip()]
    valid_parts = [p for p in req_parts if p in avail]
    if valid_parts:
        # Ensure TessBaseAPIInit3 finds all parts in the selected tessdata directory
        for d in discover_tessdata_dirs():
            if all((d / f"{p}.traineddata").is_file() for p in valid_parts):
                return str(d), "+".join(valid_parts)
    if "eng" in avail:
        for d in discover_tessdata_dirs():
            if (d / "eng.traineddata").is_file():
                return str(d), "eng"
    return tess_dir, avail[0]


def _load_libtesseract() -> ctypes.CDLL | None:
    for lib_name in ("libtesseract.so.5.5", "libtesseract.so.5", "libtesseract.so"):
        try:
            lib = ctypes.CDLL(lib_name)
            lib.TessBaseAPICreate.restype = ctypes.c_void_p
            lib.TessBaseAPIInit3.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p]
            lib.TessBaseAPIInit3.restype = ctypes.c_int
            lib.TessBaseAPISetImage.argtypes = [
                ctypes.c_void_p,
                ctypes.c_char_p,
                ctypes.c_int,
                ctypes.c_int,
                ctypes.c_int,
                ctypes.c_int,
            ]
            lib.TessBaseAPIGetUTF8Text.argtypes = [ctypes.c_void_p]
            lib.TessBaseAPIGetUTF8Text.restype = ctypes.c_void_p
            lib.TessDeleteText.argtypes = [ctypes.c_void_p]
            lib.TessBaseAPIEnd.argtypes = [ctypes.c_void_p]
            lib.TessBaseAPIDelete.argtypes = [ctypes.c_void_p]
            return lib
        except Exception:
            continue
    return None


def _ocr_single_pil(gray_img: Image.Image, tess_dir: str | None, lang: str, lib: ctypes.CDLL | None, tess_bin: str | None, temp_path: Path | None) -> tuple[str, str]:
    if lib is not None and tess_dir:
        api = lib.TessBaseAPICreate()
        if api:
            try:
                rc = lib.TessBaseAPIInit3(api, tess_dir.encode("utf-8"), lang.encode("utf-8"))
                if rc == 0:
                    raw = gray_img.tobytes()
                    lib.TessBaseAPISetImage(api, raw, gray_img.width, gray_img.height, 1, gray_img.width)
                    ptr = lib.TessBaseAPIGetUTF8Text(api)
                    text = ""
                    if ptr:
                        text = ctypes.string_at(ptr).decode("utf-8", errors="replace")
                        lib.TessDeleteText(ptr)
                    return text.strip(), "libtesseract"
            finally:
                try:
                    lib.TessBaseAPIEnd(api)
                    lib.TessBaseAPIDelete(api)
                except Exception:
                    pass

    if tess_bin and temp_path is not None:
        try:
            tmp_file = temp_path.with_name(f"{temp_path.stem}_ocr.png")
            gray_img.save(tmp_file, "PNG")
            proc = subprocess.run(
                [tess_bin, str(tmp_file), "stdout", "-l", lang],
                capture_output=True,
                text=True,
                timeout=8.0,
                check=False,
            )
            tmp_file.unlink(missing_ok=True)
            if proc.returncode == 0:
                return proc.stdout.strip(), "tesseract-cli"
        except Exception:
            pass
    return "", "unavailable"


def _score_ocr_text(txt: str) -> float:
    if not txt:
        return 0.0
    alnum = sum(1 for ch in txt if ch.isalnum())
    words = len([w for w in txt.split() if len(w) >= 2])
    noise = sum(1 for ch in txt if ch in "~`|\\^_[]{}")
    return float(alnum) + (words * 2.5) - (noise * 1.5)


def run_ocr(pil_img: Image.Image, requested_lang: str, temp_hint: Path | None = None) -> tuple[str, str, str]:
    tess_dir, resolved_lang = resolve_ocr_lang(requested_lang)
    lib = _load_libtesseract()
    tess_bin = shutil.which("tesseract")

    gray = pil_img.convert("L")
    if gray.width < 420 or gray.height < 180:
        scale = 2 if min(gray.width, gray.height) >= 40 else 3
        gray = gray.resize((gray.width * scale, gray.height * scale), Image.Resampling.LANCZOS)
    gray = ImageOps.autocontrast(gray, cutoff=1)

    # Check average brightness to invert dark-mode UI screenshots cleanly
    hist = gray.histogram()
    total_px = max(1, sum(hist))
    mean_lum = sum(i * hist[i] for i in range(256)) / total_px

    primary_img = ImageOps.invert(gray) if mean_lum < 125 else gray
    text1, backend1 = _ocr_single_pil(primary_img, tess_dir, resolved_lang, lib, tess_bin, temp_hint)

    # Test opposite polarity if dark/borderline luminance or sparse output
    if 85 <= mean_lum <= 165 or len(text1.strip()) < 6:
        alt_img = ImageOps.invert(primary_img)
        text2, backend2 = _ocr_single_pil(alt_img, tess_dir, resolved_lang, lib, tess_bin, temp_hint)
        if _score_ocr_text(text2) > _score_ocr_text(text1) + 2.0:
            return text2, backend2, resolved_lang

    return text1, backend1, resolved_lang


def extract_entities(text: str) -> list[dict[str, Any]]:
    src = str(text or "")
    if not src.strip():
        return []
    out: list[dict[str, Any]] = []
    seen: set[tuple[str, str]] = set()

    def push(kind: str, val: str, label: str = "") -> None:
        if len(out) >= 12:
            return
        clean = val.strip()
        if not clean:
            return
        key = (kind, clean)
        if key in seen:
            return
        seen.add(key)
        out.append({"kind": kind, "value": clean, "label": label or clean})

    for m in _URL_RE.finditer(src):
        url = m.group(0).rstrip(".,;:")
        push("url", url, url)

    for m in _EMAIL_RE.finditer(src):
        push("email", m.group(0))

    for m in _HEX_COLOR_RE.finditer(src):
        push("color", m.group(0).upper())

    for m in _PATH_RE.finditer(src):
        push("path", m.group(1))

    for m in _PHONE_RE.finditer(src):
        cand = m.group(0).strip()
        digits = "".join(ch for ch in cand if ch.isdigit())
        # Filter out typical dates like 2026-12-15 or short numbers
        if 8 <= len(digits) <= 15 and not re.match(r"^(?:19|20)\d{2}[-./]\d{2}[-./]\d{2}$", cand):
            push("phone", cand)

    return out


def cmd_capture(mode: str) -> dict[str, Any]:
    work_dir = runtime_dir()
    prune_temp_files(work_dir)
    ts = int(time.time() * 1000)
    out_path = work_dir / f"frame-{ts}.png"

    norm_mode = (mode or "monitor").strip().lower()
    if norm_mode == "clipboard":
        wl_paste = shutil.which("wl-paste")
        if not wl_paste:
            return {"ok": False, "action": "capture", "error": "wl-paste not found"}
        try:
            proc = subprocess.run(
                [wl_paste, "--type", "image/png"],
                capture_output=True,
                timeout=3.0,
                check=False,
            )
            if proc.returncode != 0 or len(proc.stdout) < 64:
                return {"ok": False, "action": "capture", "error": "No PNG image currently in clipboard"}
            out_path.write_bytes(proc.stdout)
        except Exception as exc:
            return {"ok": False, "action": "capture", "error": f"Clipboard capture failed: {exc}"}
    else:
        spec = shutil.which("spectacle")
        if not spec:
            return {"ok": False, "action": "capture", "error": "spectacle command not found"}
        flag_map = {
            "monitor": "-m",
            "fullscreen": "-f",
            "window": "-a",
            "region": "-r",
        }
        flag = flag_map.get(norm_mode, "-m")
        timeout_sec = 45.0 if norm_mode == "region" else 8.0
        try:
            proc = subprocess.run(
                [spec, flag, "-b", "-n", "-o", str(out_path)],
                capture_output=True,
                text=True,
                timeout=timeout_sec,
                check=False,
            )
            # Some virtual/headless setups reject -m ("current monitor"); fall back to -f
            if norm_mode == "monitor" and (not out_path.is_file() or out_path.stat().st_size < 64):
                subprocess.run(
                    [spec, "-f", "-b", "-n", "-o", str(out_path)],
                    capture_output=True,
                    text=True,
                    timeout=8.0,
                    check=False,
                )
            if not out_path.is_file() or out_path.stat().st_size < 64:
                if norm_mode == "region" and proc.returncode != 0:
                    return {"ok": False, "action": "capture", "cancelled": True, "mode": norm_mode}
                return {"ok": False, "action": "capture", "error": "Screen capture produced no image"}
        except subprocess.TimeoutExpired:
            return {"ok": False, "action": "capture", "cancelled": True, "error": "Screen capture timed out"}
        except Exception as exc:
            return {"ok": False, "action": "capture", "error": f"Screen capture error: {exc}"}

    try:
        with Image.open(out_path) as im:
            w, h = im.size
    except Exception as exc:
        return {"ok": False, "action": "capture", "error": f"Invalid captured image: {exc}"}

    return {
        "ok": True,
        "action": "capture",
        "mode": norm_mode,
        "imagePath": str(out_path),
        "width": int(w),
        "height": int(h),
    }


def cmd_analyze(image_path: str, crop_norm: str | None, lang: str) -> dict[str, Any]:
    src_path = Path(str(image_path or "")).expanduser()
    if not src_path.is_file():
        return {"ok": False, "action": "analyze", "error": f"Image not found: {src_path}"}

    work_dir = runtime_dir()
    try:
        img = Image.open(src_path)
        img.load()
    except Exception as exc:
        return {"ok": False, "action": "analyze", "error": f"Failed to open image: {exc}"}

    full_w, full_h = img.size
    crop_img = img
    crop_path = src_path

    if crop_norm:
        try:
            nx, ny, nw, nh = [float(v.strip()) for v in crop_norm.split(",")]
            nx = max(0.0, min(1.0, nx))
            ny = max(0.0, min(1.0, ny))
            nw = max(0.0, min(1.0 - nx, nw))
            nh = max(0.0, min(1.0 - ny, nh))
            x0 = max(0, min(full_w - 8, int(round(nx * full_w))))
            y0 = max(0, min(full_h - 8, int(round(ny * full_h))))
            x1 = max(x0 + 8, min(full_w, int(round((nx + nw) * full_w))))
            y1 = max(y0 + 8, min(full_h, int(round((ny + nh) * full_h))))
            crop_img = img.crop((x0, y0, x1, y1))
            crop_path = work_dir / f"crop-{int(time.time() * 1000)}.png"
            crop_img.save(crop_path, "PNG")
        except Exception as exc:
            return {"ok": False, "action": "analyze", "error": f"Invalid crop-norm '{crop_norm}': {exc}"}

    _, avail_langs = available_ocr_langs()
    ocr_text, ocr_backend, resolved_lang = run_ocr(crop_img, lang, crop_path)
    qr_codes = qr_decoder.decode_qr_image(crop_img, str(crop_path))
    entities = extract_entities(ocr_text)

    # Also promote QR-extracted URLs/entities cleanly if OCR missed them
    return {
        "ok": True,
        "action": "analyze",
        "cropPath": str(crop_path),
        "cropWidth": int(crop_img.width),
        "cropHeight": int(crop_img.height),
        "text": ocr_text,
        "ocrBackend": ocr_backend,
        "ocrLang": resolved_lang,
        "availableLangs": avail_langs,
        "qrCodes": qr_codes,
        "entities": entities,
    }


def _http_json_post(url: str, payload: dict[str, Any], headers: dict[str, str], timeout: float = 25.0) -> dict[str, Any]:
    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json", **headers},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8", errors="replace"))


def _image_to_base64_png(image_path: Path) -> str:
    with Image.open(image_path) as im:
        im_rgb = im.convert("RGB")
        if max(im_rgb.size) > 1600:
            im_rgb.thumbnail((1600, 1600), Image.Resampling.LANCZOS)
        tmp_buf = runtime_dir() / f"ai-tmp-{os.getpid()}.png"
        try:
            im_rgb.save(tmp_buf, "PNG")
            return base64.b64encode(tmp_buf.read_bytes()).decode("ascii")
        finally:
            tmp_buf.unlink(missing_ok=True)


def _ollama_running(base_url: str) -> bool:
    try:
        with urllib.request.urlopen(f"{base_url.rstrip('/')}/api/tags", timeout=0.45) as resp:
            return resp.status == 200
    except Exception:
        return False


def cmd_ask(
    image_path: str,
    prompt: str,
    ocr_text: str,
    provider: str,
    api_key: str,
    base_url: str,
    model: str,
) -> dict[str, Any]:
    clean_prompt = str(prompt or "").strip() or "Explain what is shown in this screen region clearly and concisely."
    clean_ocr = str(ocr_text or "").strip()

    if is_sandbox():
        snippet = (clean_ocr[:140] + "…") if len(clean_ocr) > 140 else clean_ocr
        ans = (
            f"[Sandbox Offline Visual AI Preview]\n"
            f"Prompt: {clean_prompt}\n"
            + (f"Context from OCR: \"{snippet}\"\n" if snippet else "Image inspected cleanly.\n")
            + "Ready to connect Gemini, OpenAI, local Ollama Vision, or CLI (`gemini` / `claude`) outside sandbox."
        )
        return {"ok": True, "action": "ask", "sandbox": True, "provider": "sandbox", "answer": ans}

    img_p = Path(str(image_path or "")).expanduser()
    b64_img = _image_to_base64_png(img_p) if img_p.is_file() else ""

    gemini_key = api_key or os.environ.get("GEMINI_API_KEY") or os.environ.get("GOOGLE_API_KEY") or ""
    openai_key = api_key or os.environ.get("OPENAI_API_KEY") or ""
    ollama_url = base_url or os.environ.get("OLLAMA_HOST") or "http://127.0.0.1:11434"

    chosen = (provider or "auto").strip().lower()
    if chosen == "auto":
        if gemini_key:
            chosen = "gemini"
        elif openai_key:
            chosen = "openai"
        elif _ollama_running(ollama_url):
            chosen = "ollama"
        elif shutil.which("gemini"):
            chosen = "cli_gemini"
        elif shutil.which("claude"):
            chosen = "cli_claude"
        else:
            return {
                "ok": False,
                "action": "ask",
                "error": (
                    "No Vision AI provider configured. Set GEMINI_API_KEY / OPENAI_API_KEY, "
                    "add an API key in Visual Intelligence Settings, or run local Ollama (`ollama serve`)."
                ),
            }

    full_prompt = clean_prompt
    if clean_ocr:
        full_prompt = f"{clean_prompt}\n\n[Extracted OCR Text]:\n{clean_ocr}"

    try:
        if chosen == "gemini":
            if not gemini_key:
                return {"ok": False, "action": "ask", "error": "Missing GEMINI_API_KEY"}
            mdl = model or "gemini-2.5-flash"
            url = f"https://generativelanguage.googleapis.com/v1beta/models/{mdl}:generateContent?key={gemini_key}"
            parts: list[dict[str, Any]] = [{"text": full_prompt}]
            if b64_img:
                parts.append({"inline_data": {"mime_type": "image/png", "data": b64_img}})
            res = _http_json_post(url, {"contents": [{"parts": parts}]}, {})
            txt = res["candidates"][0]["content"]["parts"][0]["text"]
            return {"ok": True, "action": "ask", "provider": f"gemini ({mdl})", "answer": str(txt).strip()}

        if chosen == "openai":
            if not openai_key:
                return {"ok": False, "action": "ask", "error": "Missing OPENAI_API_KEY"}
            mdl = model or "gpt-4o-mini"
            endpoint = (base_url or "https://api.openai.com/v1").rstrip("/") + "/chat/completions"
            content: list[dict[str, Any]] = [{"type": "text", "text": full_prompt}]
            if b64_img:
                content.append({"type": "image_url", "image_url": {"url": f"data:image/png;base64,{b64_img}"}})
            res = _http_json_post(
                endpoint,
                {"model": mdl, "messages": [{"role": "user", "content": content}], "max_tokens": 900},
                {"Authorization": f"Bearer {openai_key}"},
            )
            txt = res["choices"][0]["message"]["content"]
            return {"ok": True, "action": "ask", "provider": f"openai ({mdl})", "answer": str(txt).strip()}

        if chosen == "ollama":
            mdl = model or "llama3.2-vision"
            payload: dict[str, Any] = {"model": mdl, "prompt": full_prompt, "stream": False}
            if b64_img:
                payload["images"] = [b64_img]
            res = _http_json_post(f"{ollama_url.rstrip('/')}/api/generate", payload, {}, timeout=35.0)
            return {"ok": True, "action": "ask", "provider": f"ollama ({mdl})", "answer": str(res.get("response", "")).strip()}

        if chosen in ("cli_gemini", "cli_claude"):
            bin_name = "gemini" if chosen == "cli_gemini" else "claude"
            cli_bin = shutil.which(bin_name)
            if not cli_bin:
                return {"ok": False, "action": "ask", "error": f"{bin_name} CLI not found"}
            # Prompt on stdin: both CLIs read it there, and arguments are visible to every user.
            proc = subprocess.run(
                [cli_bin, "-p"] if chosen == "cli_claude" else [cli_bin],
                input=full_prompt,
                capture_output=True,
                text=True,
                timeout=28.0,
                check=False,
            )
            ans = proc.stdout.strip() or proc.stderr.strip()
            if proc.returncode != 0 or not ans:
                return {"ok": False, "action": "ask", "error": ans or f"{bin_name} exited with status {proc.returncode}"}
            return {"ok": True, "action": "ask", "provider": bin_name, "answer": ans}

        return {"ok": False, "action": "ask", "error": f"Unknown AI provider: {chosen}"}
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", errors="replace")[:260]
        return {"ok": False, "action": "ask", "error": f"API HTTP {exc.code}: {body}"}
    except Exception as exc:
        return {"ok": False, "action": "ask", "error": f"Ask AI failed: {exc}"}


def _klipper_set_text(text: str) -> bool:
    """Call Klipper over D-Bus from this process; qdbus would show the text in its command line."""
    try:
        lib = ctypes.CDLL("libdbus-1.so.3")
    except OSError:
        return False
    lib.dbus_bus_get.restype = ctypes.c_void_p
    lib.dbus_message_new_method_call.restype = ctypes.c_void_p
    lib.dbus_connection_send_with_reply_and_block.restype = ctypes.c_void_p
    lib.dbus_connection_send_with_reply_and_block.argtypes = [
        ctypes.c_void_p,
        ctypes.c_void_p,
        ctypes.c_int,
        ctypes.c_void_p,
    ]
    session_bus, type_string, type_invalid = 0, ord("s"), 0
    conn = lib.dbus_bus_get(session_bus, None)
    if not conn:
        return False
    msg = lib.dbus_message_new_method_call(
        b"org.kde.klipper", b"/klipper", b"org.kde.klipper.klipper", b"setClipboardContents"
    )
    value = ctypes.c_char_p(text.encode("utf-8"))
    lib.dbus_message_append_args(ctypes.c_void_p(msg), type_string, ctypes.byref(value), type_invalid)
    return bool(lib.dbus_connection_send_with_reply_and_block(conn, msg, 2500, None))


def cmd_copy_text(text: str) -> dict[str, Any]:
    wl = shutil.which("wl-copy")
    if wl:
        proc = subprocess.run([wl], input=text.encode("utf-8"), timeout=3.0, check=False)
        if proc.returncode == 0:
            return {"ok": True, "action": "copy-text"}
    if _klipper_set_text(text):
        return {"ok": True, "action": "copy-text"}
    return {"ok": False, "action": "copy-text", "error": "Clipboard copy unavailable"}


def cmd_copy_image(path: str) -> dict[str, Any]:
    src = Path(str(path or "")).expanduser()
    if not src.is_file():
        return {"ok": False, "action": "copy-image", "error": "Crop image missing"}
    wl = shutil.which("wl-copy")
    if not wl:
        return {"ok": False, "action": "copy-image", "error": "wl-copy not found"}
    proc = subprocess.run([wl, "--type", "image/png"], input=src.read_bytes(), timeout=3.0, check=False)
    return {"ok": proc.returncode == 0, "action": "copy-image"}


def cmd_save_image(path: str) -> dict[str, Any]:
    src = Path(str(path or "")).expanduser()
    if not src.is_file():
        return {"ok": False, "action": "save-image", "error": "Crop image missing"}
    pic_root = Path(os.environ.get("XDG_PICTURES_DIR") or (Path.home() / "Pictures"))
    dest_dir = pic_root / "VisualIntelligence"
    dest_dir.mkdir(parents=True, exist_ok=True)
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    dest = dest_dir / f"vi-{stamp}.png"
    shutil.copy2(src, dest)
    return {"ok": True, "action": "save-image", "savedPath": str(dest)}


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="vi_engine.py")
    parser.add_argument("--nonce", default="", help=argparse.SUPPRESS)
    sub = parser.add_subparsers(dest="subcmd")

    cap_p = sub.add_parser("capture")
    cap_p.add_argument("--mode", default="monitor")

    ana_p = sub.add_parser("analyze")
    ana_p.add_argument("--image", required=True)
    ana_p.add_argument("--crop-norm", default="")
    ana_p.add_argument("--lang", default="eng")

    ask_p = sub.add_parser("ask")
    ask_p.add_argument("--request-file", required=True)

    ct_p = sub.add_parser("copy-text")
    ct_p.add_argument("--request-file", required=True)

    ci_p = sub.add_parser("copy-image")
    ci_p.add_argument("--image", required=True)

    si_p = sub.add_parser("save-image")
    si_p.add_argument("--image", required=True)

    sub.add_parser("langs")

    args = parser.parse_args(argv[1:])
    req: dict[str, str] = {}
    if args.subcmd in ("ask", "copy-text"):
        try:
            req = read_request(args.request_file)
        except (OSError, ValueError):
            out = {"ok": False, "action": args.subcmd, "error": "Could not read the request from the widget"}
            print(json.dumps(out, separators=(",", ":")))
            return 0

    if args.subcmd == "capture":
        out = cmd_capture(args.mode)
    elif args.subcmd == "analyze":
        out = cmd_analyze(args.image, args.crop_norm or None, args.lang)
    elif args.subcmd == "ask":
        out = cmd_ask(
            req.get("image", ""),
            req.get("prompt", ""),
            req.get("ocrText", ""),
            req.get("provider", "auto"),
            req.get("apiKey", ""),
            req.get("baseUrl", ""),
            req.get("model", ""),
        )
    elif args.subcmd == "copy-text":
        out = cmd_copy_text(req.get("text", ""))
    elif args.subcmd == "copy-image":
        out = cmd_copy_image(args.image)
    elif args.subcmd == "save-image":
        out = cmd_save_image(args.image)
    elif args.subcmd == "langs":
        tess_dir, avail = available_ocr_langs()
        out = {"ok": True, "action": "langs", "tessdataDir": tess_dir or "", "langs": avail}
    else:
        out = {"ok": False, "error": "Missing or unknown subcommand"}

    print(json.dumps(out, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
