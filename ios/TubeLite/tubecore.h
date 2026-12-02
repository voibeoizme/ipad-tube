// Giao diện C của lõi Rust (core/src/ffi.rs).
#ifndef TUBECORE_H
#define TUBECORE_H
#include <stdint.h>

/// Khởi động lõi, trả về cổng proxy nội bộ tại 127.0.0.1 (0 nếu lỗi).
uint16_t tube_init(const char *storage_dir);
/// Gọi hàm API bằng JSON, chặn tới khi xong. Kết quả JSON {"ok":...} hoặc {"error":"..."}.
char *tube_call(const char *method, const char *args_json);
/// Giải phóng chuỗi do tube_call trả về.
void tube_free(char *s);

#endif
