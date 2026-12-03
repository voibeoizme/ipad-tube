//! Giao diện C cho Swift. Xem ios/TubeLite/tubecore.h.

use std::ffi::{c_char, CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};

fn from_c(p: *const c_char) -> String {
    if p.is_null() {
        return String::new();
    }
    unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
}

fn to_c(s: String) -> *mut c_char {
    CString::new(s.replace('\0', "")).map(CString::into_raw).unwrap_or(std::ptr::null_mut())
}

/// Khởi động lõi. Trả về cổng của proxy nội bộ (0 nếu lỗi).
#[no_mangle]
pub extern "C" fn tube_init(storage_dir: *const c_char) -> u16 {
    let dir = from_c(storage_dir);
    match catch_unwind(AssertUnwindSafe(|| crate::init(&dir))) {
        Ok(Ok(port)) => port,
        Ok(Err(e)) => {
            eprintln!("[tubecore] init lỗi: {e:#}");
            0
        }
        Err(_) => 0,
    }
}

/// Gọi API (chặn tới khi xong, hãy gọi từ luồng nền). Kết quả là chuỗi JSON, nhớ gọi tube_free.
#[no_mangle]
pub extern "C" fn tube_call(method: *const c_char, args_json: *const c_char) -> *mut c_char {
    let method = from_c(method);
    let args = from_c(args_json);
    let out = catch_unwind(AssertUnwindSafe(|| crate::call(&method, &args)))
        .unwrap_or_else(|_| r#"{"error":"Lõi gặp sự cố (panic)"}"#.to_string());
    to_c(out)
}

/// Con trỏ do `to_c` cấp, Swift trả lại đúng một lần.
#[no_mangle]
#[allow(clippy::not_unsafe_ptr_arg_deref)]
pub extern "C" fn tube_free(s: *mut c_char) {
    if !s.is_null() {
        unsafe { drop(CString::from_raw(s)) };
    }
}
