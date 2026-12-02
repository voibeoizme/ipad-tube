//! Công cụ thử lõi trên máy tính: `cargo run --bin tubecli -- search "lofi"`
//! Proxy vẫn chạy khi lệnh `serve` để thử phát bằng VLC/Safari: `cargo run --bin tubecli -- serve`

fn main() {
    let mut args = std::env::args().skip(1);
    let method = args.next().unwrap_or_else(|| "info".into());
    let dir = std::env::temp_dir().join("tubecore");
    let port = tubecore::init(dir.to_str().unwrap()).expect("init");
    eprintln!("proxy: http://127.0.0.1:{port}");
    if method == "serve" {
        loop {
            std::thread::park();
        }
    }
    let json = args.next().unwrap_or_else(|| "{}".into());
    // tiện dụng: `search lofi` thay vì `search '{"q":"lofi"}'`
    let json = if json.trim_start().starts_with('{') {
        json
    } else {
        let key = match method.as_str() {
            "search" => "q",
            _ => "id",
        };
        serde_json::json!({ key: json }).to_string()
    };
    let out = tubecore::call(&method, &json);
    let v: serde_json::Value = serde_json::from_str(&out).unwrap();
    println!("{}", serde_json::to_string_pretty(&v).unwrap());
}
