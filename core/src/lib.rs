//! Lõi Rust của app Tube cho iPad.
//!
//! - `api`: tìm kiếm, kênh, bảng tin, chi tiết video (dùng thư viện rustypipe).
//! - `proxy`: máy chủ HTTP nhỏ chạy trong app tại 127.0.0.1. AVPlayer của iOS 12 phát
//!   video qua đây, nên mọi kết nối HTTPS tới YouTube đi bằng rustls (không phụ thuộc
//!   kho chứng chỉ cũ của iOS 12).
//! - `dash`: đổi luồng DASH (MP4 tách hình/tiếng) thành HLS để AVPlayer phát được.
//! - `ffi`: các hàm C để Swift gọi.

/// Nhật ký gần đây (để người dùng gửi khi báo lỗi phát).
pub fn log(line: String) {
    static START: OnceLock<Instant> = OnceLock::new();
    let t = START.get_or_init(Instant::now).elapsed().as_secs_f64();
    let line = format!("{t:8.1} {line}");
    eprintln!("{line}");
    let mut b = LOG.lock().unwrap();
    if b.len() >= 600 {
        b.pop_front();
    }
    b.push_back(line);
}

pub fn log_text() -> String {
    LOG.lock().unwrap().iter().cloned().collect::<Vec<_>>().join("\n")
}

static LOG: Mutex<std::collections::VecDeque<String>> = Mutex::new(std::collections::VecDeque::new());

#[macro_export]
macro_rules! tlog {
    ($($a:tt)*) => { $crate::log(format!($($a)*)) };
}

pub mod account;
pub mod api;
pub mod dash;
pub mod hlsclient;
pub mod downloads;
pub mod livechat;
pub mod web;
pub mod ffi;
pub mod proxy;
pub mod services;
pub mod subs_io;

use anyhow::Result;
use rustypipe::client::RustyPipe;
use rustypipe::model::VideoPlayer;
use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Instant;
use tokio::runtime::Runtime;

pub struct Core {
    pub rp: RustyPipe,
    pub http: reqwest::Client,
    pub port: u16,
    /// Thư mục lưu dữ liệu của lõi.
    pub storage_dir: String,
    /// Thông tin luồng video theo id (hết hạn sau vài giờ).
    pub players: tokio::sync::Mutex<HashMap<String, (Arc<VideoPlayer>, Instant)>>,
    /// Khoá theo video để không lấy thông tin luồng nhiều lần cùng lúc.
    pub player_locks: Mutex<HashMap<String, Arc<tokio::sync::Mutex<()>>>>,
    /// Danh sách phát HLS (VOD) đã tải: URL -> nội dung. Không đổi nên giữ lại được.
    pub playlists: Mutex<std::collections::VecDeque<(String, Arc<str>)>>,
    /// Mã đăng nhập đang chờ duyệt.
    pub login: Mutex<Option<Arc<rustypipe::client::OauthDeviceCode>>>,
    /// Tên, ảnh của tài khoản đã đăng nhập.
    pub account: Mutex<Option<serde_json::Value>>,
    /// Các lượt tải video về máy.
    pub downloads: Mutex<HashMap<String, downloads::Job>>,
    /// Danh sách "tải thêm" đang mở.
    pub pagers: Mutex<HashMap<u64, api::Pager>>,
    /// Bảng phân đoạn DASH đã đọc: "id/itag" -> danh sách phân đoạn.
    pub dash_index: tokio::sync::Mutex<HashMap<String, Arc<dash::Index>>>,
    next_id: AtomicU64,
    pub started: Instant,
}

impl Core {
    pub fn new_id(&self) -> u64 {
        self.next_id.fetch_add(1, Ordering::Relaxed) + 1
    }
    pub fn local(&self, path: &str) -> String {
        format!("http://127.0.0.1:{}{}", self.port, path)
    }
}

static RT: OnceLock<Runtime> = OnceLock::new();
static CORE: OnceLock<Arc<Core>> = OnceLock::new();

pub fn runtime() -> &'static Runtime {
    RT.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(3)
            .enable_all()
            .thread_name("tubecore")
            .build()
            .expect("tokio runtime")
    })
}

pub fn core() -> Option<Arc<Core>> {
    CORE.get().cloned()
}

/// Khởi động lõi: tạo client YouTube và mở proxy tại 127.0.0.1. Trả về cổng proxy.
pub fn init(storage_dir: &str) -> Result<u16> {
    if let Some(c) = CORE.get() {
        return Ok(c.port);
    }
    let rt = runtime();
    let storage_dir = storage_dir.to_string();
    let core = rt.block_on(async move {
        let _ = std::fs::create_dir_all(&storage_dir);
        let rp = RustyPipe::builder()
            .storage_dir(&storage_dir)
            .no_botguard()
            .no_reporter()
            .lang(rustypipe::param::Language::Vi)
            .country(rustypipe::param::Country::Vn)
            .build()?;
        let http = reqwest::Client::builder()
            .connect_timeout(std::time::Duration::from_secs(10))
            // Hết thời gian khi không nhận thêm byte nào (không phải tổng thời gian):
            // kết nối bị treo thì thử lại thay vì để video đứng hình mãi.
            .read_timeout(std::time::Duration::from_secs(15))
            .pool_idle_timeout(std::time::Duration::from_secs(50))
            .tcp_keepalive(std::time::Duration::from_secs(30))
            .build()?;
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
        let port = listener.local_addr()?.port();
        let core = Arc::new(Core {
            rp,
            http,
            port,
            storage_dir: storage_dir.clone(),
            players: Default::default(),
            player_locks: Default::default(),
            playlists: Default::default(),
            login: Default::default(),
            account: Default::default(),
            downloads: Default::default(),
            pagers: Default::default(),
            dash_index: Default::default(),
            next_id: AtomicU64::new(0),
            started: Instant::now(),
        });
        let router = proxy::router(core.clone());
        tokio::spawn(async move {
            if let Err(e) = axum::serve(listener, router).await {
                eprintln!("[tubecore] proxy dừng: {e}");
            }
        });
        Ok::<_, anyhow::Error>(core)
    })?;
    let port = core.port;
    let _ = CORE.set(core);
    Ok(CORE.get().map(|c| c.port).unwrap_or(port))
}

/// Gọi một hàm API bằng JSON. Luôn trả về JSON: {"ok": ...} hoặc {"error": "..."}.
pub fn call(method: &str, args: &str) -> String {
    let Some(core) = core() else {
        return serde_json::json!({"error": "Lõi chưa khởi động"}).to_string();
    };
    let args: serde_json::Value = serde_json::from_str(args).unwrap_or(serde_json::Value::Null);
    let method = method.to_string();
    // Không để màn hình chờ mãi: quá 40 giây thì báo lỗi (có nút thử lại).
    // Trừ các việc vốn lâu: tải về, chờ đăng nhập, gộp nhiều kênh.
    let long = matches!(method.as_str(), "download" | "auth_poll" | "feed" | "import");
    let res = runtime().block_on(async move {
        if long {
            return api::dispatch(&core, &method, &args).await;
        }
        match tokio::time::timeout(std::time::Duration::from_secs(40), api::dispatch(&core, &method, &args)).await {
            Ok(r) => r,
            Err(_) => Err(anyhow::anyhow!("Mạng chậm quá, thử lại nhé")),
        }
    });
    match res {
        Ok(v) => serde_json::json!({ "ok": v }).to_string(),
        Err(e) => serde_json::json!({ "error": api::friendly_error(&e) }).to_string(),
    }
}
