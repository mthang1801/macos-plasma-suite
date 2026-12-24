//! Reads text with `libtesseract`, if the system has it.
//!
//! Why this needs `unsafe`: it is a C library, and it is opened at run time,
//! so that the agent also builds and starts without it. It is a crate of its
//! own so that the agent's stays without `unsafe`. Its interface is safe.

use std::ffi::{CStr, CString, c_char, c_int, c_uchar, c_void};
use std::os::unix::ffi::OsStrExt;
use std::path::Path;

/// `TessBaseAPI *`
type Api = *mut c_void;

pub struct Library {
    create: unsafe extern "C" fn() -> Api,
    init: unsafe extern "C" fn(Api, *const c_char, *const c_char) -> c_int,
    set_image: unsafe extern "C" fn(Api, *const c_uchar, c_int, c_int, c_int, c_int),
    get_text: unsafe extern "C" fn(Api) -> *mut c_char,
    delete_text: unsafe extern "C" fn(*const c_char),
    end: unsafe extern "C" fn(Api),
    delete: unsafe extern "C" fn(Api),
    /// Keeps the functions above valid.
    _library: libloading::Library,
}

/// Ends and frees it, whatever happens.
struct Session<'a> {
    library: &'a Library,
    api: Api,
}

impl Drop for Session<'_> {
    fn drop(&mut self) {
        // SAFETY: `api` came from `create`, is not null and is used nowhere
        // else; `end` allows an `api` whose `init` failed.
        unsafe {
            (self.library.end)(self.api);
            (self.library.delete)(self.api);
        }
    }
}

impl Library {
    /// `None`: it is not installed, or is not what is expected.
    #[must_use]
    pub fn open() -> Option<Self> {
        [
            "libtesseract.so.5.5",
            "libtesseract.so.5",
            "libtesseract.so",
        ]
        .into_iter()
        .find_map(Self::open_as)
    }

    fn open_as(name: &str) -> Option<Self> {
        // SAFETY: the system's own library of that name; loading it runs only
        // its constructors. The types are those of tesseract/capi.h, which are
        // the same in all versions 5.
        unsafe {
            let library = libloading::Library::new(name).ok()?;
            Some(Self {
                create: *library.get(b"TessBaseAPICreate\0").ok()?,
                init: *library.get(b"TessBaseAPIInit3\0").ok()?,
                set_image: *library.get(b"TessBaseAPISetImage\0").ok()?,
                get_text: *library.get(b"TessBaseAPIGetUTF8Text\0").ok()?,
                delete_text: *library.get(b"TessDeleteText\0").ok()?,
                end: *library.get(b"TessBaseAPIEnd\0").ok()?,
                delete: *library.get(b"TessBaseAPIDelete\0").ok()?,
                _library: library,
            })
        }
    }

    /// The text in a picture with one byte for each pixel. `None`: these
    /// languages (as `eng+vie`) cannot be used, or the sizes are wrong.
    #[must_use]
    pub fn read(
        &self,
        tessdata: &Path,
        languages: &str,
        gray: &[u8],
        width: usize,
        height: usize,
    ) -> Option<String> {
        if gray.is_empty() || width.checked_mul(height) != Some(gray.len()) {
            return None;
        }
        let (width, height) = (c_int::try_from(width).ok()?, c_int::try_from(height).ok()?);
        let tessdata = CString::new(tessdata.as_os_str().as_bytes()).ok()?;
        let languages = CString::new(languages).ok()?;
        // SAFETY: takes nothing.
        let api = unsafe { (self.create)() };
        if api.is_null() {
            return None;
        }
        let session = Session { library: self, api };
        // SAFETY: `api` is valid, and both texts end with a zero and live on.
        if unsafe { (self.init)(session.api, tessdata.as_ptr(), languages.as_ptr()) } != 0 {
            return None;
        }
        // SAFETY: `gray` has `height` lines of `width` bytes, as was checked.
        // The library copies the picture.
        unsafe { (self.set_image)(session.api, gray.as_ptr(), width, height, 1, width) };
        // SAFETY: `init` went well and there is a picture.
        let text = unsafe { (self.get_text)(session.api) };
        if text.is_null() {
            return Some(String::new());
        }
        // SAFETY: not null; it ends with a zero and is ours until it is deleted.
        let copy = unsafe { CStr::from_ptr(text) }
            .to_string_lossy()
            .into_owned();
        // SAFETY: from `get_text`, and not used after this.
        unsafe { (self.delete_text)(text) };
        Some(copy)
    }
}
