//! C interface to the two Rust text libraries: English text to phonemes, and Hebrew numbers to words.
//! Both live in one static library, since two Rust static libraries would clash at link time.
use std::ffi::{c_char, CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::Path;

fn read<'a>(s: *const c_char) -> Option<&'a str> {
    if s.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(s) }.to_str().ok()
}

fn give(s: Option<String>) -> *mut c_char {
    s.and_then(|s| CString::new(s.replace('\0', "")).ok())
        .map_or(std::ptr::null_mut(), CString::into_raw)
}

#[no_mangle]
pub extern "C" fn ktt_g2p_new(data_dir: *const c_char) -> *mut polyg2p::G2p {
    let Some(dir) = read(data_dir) else { return std::ptr::null_mut() };
    catch_unwind(|| Box::into_raw(Box::new(polyg2p::G2p::new(Some(Path::new(dir))))))
        .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub extern "C" fn ktt_g2p_english(g2p: *const polyg2p::G2p, text: *const c_char) -> *mut c_char {
    let (Some(g2p), Some(text)) = (unsafe { g2p.as_ref() }, read(text)) else { return std::ptr::null_mut() };
    let lang = polyg2p::Lang::parse("en").expect("English is built in");
    give(catch_unwind(AssertUnwindSafe(|| g2p.phonemize(text, lang))).ok())
}

#[no_mangle]
pub extern "C" fn ktt_hebrew_words(text: *const c_char) -> *mut c_char {
    let Some(text) = read(text) else { return std::ptr::null_mut() };
    give(catch_unwind(|| heb_tts_normalizer::normalize(text, &heb_tts_normalizer::Config::default())).ok())
}

#[no_mangle]
pub extern "C" fn ktt_string_free(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) });
    }
}
