//! C interface over adblock-rust for Keystone. See include/adblock_ffi.h.

use std::collections::HashSet;
use std::ffi::{c_char, CStr, CString};
use std::ptr;

use adblock::lists::{FilterSet, ParseOptions};
use adblock::request::Request;
use adblock::Engine;

pub struct ABEngine {
    engine: Engine,
    filter_count: usize,
}

// The request filter calls `ab_engine_check` from several IO threads at once.
const _: fn() = || {
    fn assert_thread_safe<T: Send + Sync>() {}
    assert_thread_safe::<ABEngine>();
};

unsafe fn str_arg<'a>(value: *const c_char) -> Option<&'a str> {
    if value.is_null() {
        return None;
    }
    CStr::from_ptr(value).to_str().ok()
}

fn into_c_string(value: String) -> *mut c_char {
    CString::new(value).map(CString::into_raw).unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn ab_engine_new(rules: *const c_char) -> *mut ABEngine {
    let rules = str_arg(rules).unwrap_or("");
    let mut filters = FilterSet::new(false);
    filters.add_filter_list(rules.to_owned(), ParseOptions::default());
    let filter_count = rules
        .lines()
        .filter(|line| {
            let line = line.trim();
            !line.is_empty() && !line.starts_with('!') && !line.starts_with('[') && !line.contains('#')
        })
        .count();
    let engine = Engine::new_with_filter_set(filters);
    Box::into_raw(Box::new(ABEngine { engine, filter_count }))
}

#[no_mangle]
pub unsafe extern "C" fn ab_engine_deserialize(data: *const u8, length: usize) -> *mut ABEngine {
    if data.is_null() {
        return ptr::null_mut();
    }
    let bytes = std::slice::from_raw_parts(data, length);
    if bytes.len() < 8 {
        return ptr::null_mut();
    }
    let (count, serialized) = bytes.split_at(8);
    let filter_count = u64::from_le_bytes(count.try_into().unwrap_or([0; 8])) as usize;
    let mut engine = Engine::default();
    match engine.deserialize(serialized) {
        Ok(()) => Box::into_raw(Box::new(ABEngine { engine, filter_count })),
        Err(_) => ptr::null_mut(),
    }
}

#[no_mangle]
pub unsafe extern "C" fn ab_engine_free(engine: *mut ABEngine) {
    if !engine.is_null() {
        drop(Box::from_raw(engine));
    }
}

#[no_mangle]
pub unsafe extern "C" fn ab_engine_serialize(engine: *const ABEngine, length: *mut usize) -> *mut u8 {
    if engine.is_null() || length.is_null() {
        return ptr::null_mut();
    }
    let engine = &*engine;
    let serialized = engine.engine.serialize();
    let mut bytes = Vec::with_capacity(serialized.len() + 8);
    bytes.extend_from_slice(&(engine.filter_count as u64).to_le_bytes());
    bytes.extend_from_slice(&serialized);
    let boxed = bytes.into_boxed_slice();
    *length = boxed.len();
    Box::into_raw(boxed) as *mut u8
}

#[no_mangle]
pub unsafe extern "C" fn ab_bytes_free(data: *mut u8, length: usize) {
    if !data.is_null() {
        drop(Box::from_raw(std::slice::from_raw_parts_mut(data, length)));
    }
}

#[no_mangle]
pub unsafe extern "C" fn ab_engine_filter_count(engine: *const ABEngine) -> usize {
    if engine.is_null() {
        0
    } else {
        (*engine).filter_count
    }
}

#[no_mangle]
pub unsafe extern "C" fn ab_engine_check(
    engine: *const ABEngine,
    url: *const c_char,
    source_url: *const c_char,
    request_type: *const c_char,
) -> bool {
    if engine.is_null() {
        return false;
    }
    let (Some(url), Some(request_type)) = (str_arg(url), str_arg(request_type)) else {
        return false;
    };
    let source = str_arg(source_url).unwrap_or("");
    let Ok(request) = Request::new(url, source, request_type, "GET") else {
        return false;
    };
    let result = (*engine).engine.check_network_request(&request);
    result.filter.is_some() && (result.exception.is_none() || result.important)
}

#[no_mangle]
pub unsafe extern "C" fn ab_engine_cosmetic(engine: *const ABEngine, url: *const c_char) -> *mut c_char {
    if engine.is_null() {
        return ptr::null_mut();
    }
    let Some(url) = str_arg(url) else {
        return ptr::null_mut();
    };
    let resources = (*engine).engine.url_cosmetic_resources(url);
    let mut hide: Vec<String> = resources.hide_selectors.into_iter().collect();
    hide.sort();
    let mut exceptions: Vec<String> = resources.exceptions.into_iter().collect();
    exceptions.sort();
    let json = serde_json::json!({
        "hide": hide,
        "exceptions": exceptions,
        "generichide": resources.generichide,
    });
    into_c_string(json.to_string())
}

#[no_mangle]
pub unsafe extern "C" fn ab_engine_hidden_selectors(
    engine: *const ABEngine,
    classes_json: *const c_char,
    ids_json: *const c_char,
    exceptions_json: *const c_char,
) -> *mut c_char {
    if engine.is_null() {
        return ptr::null_mut();
    }
    let parse = |value: *const c_char| -> Vec<String> {
        str_arg(value)
            .and_then(|text| serde_json::from_str::<Vec<String>>(text).ok())
            .unwrap_or_default()
    };
    let classes = parse(classes_json);
    let ids = parse(ids_json);
    let exceptions: HashSet<String> = parse(exceptions_json).into_iter().collect();
    let selectors = (*engine).engine.hidden_class_id_selectors(classes, ids, &exceptions);
    into_c_string(serde_json::Value::from(selectors).to_string())
}

#[no_mangle]
pub unsafe extern "C" fn ab_string_free(string: *mut c_char) {
    if !string.is_null() {
        drop(CString::from_raw(string));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn c(text: &str) -> CString {
        CString::new(text).unwrap()
    }

    #[test]
    fn blocks_and_round_trips() {
        unsafe {
            let rules = c("||ads.example^\n@@||ads.example/ok.js\nexample.com##.banner\n##.ad-box");
            let engine = ab_engine_new(rules.as_ptr());
            let page = c("https://example.com/");
            assert!(ab_engine_check(engine, c("https://ads.example/a.js").as_ptr(), page.as_ptr(), c("script").as_ptr()));
            assert!(!ab_engine_check(engine, c("https://ads.example/ok.js").as_ptr(), page.as_ptr(), c("script").as_ptr()));
            assert!(!ab_engine_check(engine, c("https://cdn.example/a.js").as_ptr(), page.as_ptr(), c("script").as_ptr()));

            let mut length = 0;
            let bytes = ab_engine_serialize(engine, &mut length);
            let restored = ab_engine_deserialize(bytes, length);
            assert!(!restored.is_null());
            assert_eq!(ab_engine_filter_count(restored), ab_engine_filter_count(engine));
            assert!(ab_engine_check(restored, c("https://ads.example/b.js").as_ptr(), page.as_ptr(), c("script").as_ptr()));
            ab_bytes_free(bytes, length);

            let cosmetic = ab_engine_cosmetic(engine, page.as_ptr());
            let json = CStr::from_ptr(cosmetic).to_str().unwrap().to_owned();
            assert!(json.contains(".banner"), "{json}");
            ab_string_free(cosmetic);

            let generic = ab_engine_hidden_selectors(engine, c("[\"ad-box\",\"x\"]").as_ptr(), c("[]").as_ptr(), c("[]").as_ptr());
            let json = CStr::from_ptr(generic).to_str().unwrap().to_owned();
            assert!(json.contains(".ad-box"), "{json}");
            ab_string_free(generic);

            ab_engine_free(engine);
            ab_engine_free(restored);
        }
    }
}
