//! Máy chủ HTTP nội bộ (127.0.0.1) cho AVPlayer và ảnh thu nhỏ.
//!
//! - `/thumb/:id`               ảnh thu nhỏ của video
//! - `/img?u=`                  ảnh đại diện kênh
//! - `/hls/:id/master.m3u8?q=`  HLS gốc của YouTube (client iOS), viết lại để đi qua proxy
//! - `/hlsm/:id?u=`             danh sách phát con của HLS gốc
//! - `/seg/:id?u=`              đoạn video của HLS gốc
//! - `/dash/:id/master.m3u8?q=` HLS tự tạo từ luồng DASH
//! - `/dash/:id/:itag/index.m3u8`, `/dseg/:id/:itag/:a-:b`
//! - `/raw/:id/:itag`           MP4 liền (hình + tiếng) hoặc M4A (chỉ tiếng), hỗ trợ Range
//! - `/dthumb/:id?t=`           ảnh bìa DeArrow
//! - `/subs/:id/:n.m3u8|.vtt`   phụ đề WebVTT cho HLS

use crate::{api, dash, services, Core};
use anyhow::{anyhow, bail, Result};
use axum::body::{Body, Bytes};
use axum::extract::{Path, Query, State};
use axum::http::{header, HeaderMap, HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::Router;
use futures::StreamExt;
use rustypipe::model::VideoPlayer;
use serde::Deserialize;
use std::sync::Arc;
use url::Url;

type S = State<Arc<Core>>;

pub fn router(core: Arc<Core>) -> Router {
    Router::new()
        .route("/thumb/:id", get(thumb))
        .route("/img", get(img))
        .route("/hls/:id/master.m3u8", get(hls_master))
        .route("/hlsm/:id", get(hls_media))
        .route("/seg/:id", get(hls_seg))
        .route("/dash/:id/master.m3u8", get(dash_master))
        .route("/dash/:id/:itag/index.m3u8", get(dash_media))
        .route("/dseg/:id/:itag/:range", get(dash_seg))
        .route("/raw/:id/:itag", get(raw))
        .route("/dthumb/:id", get(dthumb))
        .route("/cavatar/:id", get(cavatar))
        .route("/subs/:id/:file", get(subs))
        .layer(axum::middleware::from_fn(log_requests))
        .with_state(core)
}

/// Ghi log mỗi yêu cầu (đường dẫn rút gọn, Range, mã trả về, thời gian) — để dò lỗi phát.
async fn log_requests(req: axum::extract::Request, next: axum::middleware::Next) -> Response {
    let path = req.uri().path().to_string();
    let quiet = path.starts_with("/thumb") || path.starts_with("/img") || path.starts_with("/dthumb");
    let range = req.headers().get(header::RANGE).and_then(|v| v.to_str().ok()).unwrap_or("").to_string();
    let q = req.uri().query().map(|q| q.len()).unwrap_or(0);
    let t = std::time::Instant::now();
    let resp = next.run(req).await;
    if !quiet {
        let len = resp.headers().get(header::CONTENT_LENGTH).and_then(|v| v.to_str().ok()).unwrap_or("-").to_string();
        crate::tlog!("[req] {} {path} q={q} range={range} len={len} {:.0}ms", resp.status().as_u16(), t.elapsed().as_secs_f64() * 1000.0);
    }
    resp
}

struct Err(StatusCode, String);
impl IntoResponse for Err {
    fn into_response(self) -> Response {
        crate::tlog!("[proxy] {} {}", self.0, self.1);
        (self.0, self.1).into_response()
    }
}
impl From<anyhow::Error> for Err {
    fn from(e: anyhow::Error) -> Self {
        Err(StatusCode::BAD_GATEWAY, format!("{e:#}"))
    }
}
type R = std::result::Result<Response, Err>;

fn allowed_host(u: &Url) -> bool {
    let Some(h) = u.host_str() else { return false };
    u.scheme() == "https"
        && [".googlevideo.com", ".youtube.com", ".ytimg.com", ".ggpht.com", ".googleusercontent.com"]
            .iter()
            .any(|d| h.ends_with(d) || h == &d[1..])
        || h == "dearrow-thumb.ajay.app"
}

fn parse_allowed(u: &str) -> std::result::Result<Url, Err> {
    let u = Url::parse(u).map_err(|_| Err(StatusCode::BAD_REQUEST, "url hỏng".into()))?;
    if !allowed_host(&u) {
        return std::result::Result::Err(Err(StatusCode::FORBIDDEN, "host không được phép".into()));
    }
    Ok(u)
}

fn ua(core: &Core, p: &VideoPlayer) -> String {
    core.rp.query().user_agent(p.client_type).into_owned()
}

async fn fetch(core: &Core, url: &str, ua: Option<&str>, range: Option<&HeaderValue>) -> Result<reqwest::Response> {
    let mut rq = core.http.get(url);
    if let Some(ua) = ua {
        rq = rq.header(header::USER_AGENT, ua);
    }
    if let Some(r) = range {
        rq = rq.header(header::RANGE, r.clone());
    }
    Ok(rq.send().await?)
}

/// Chuyển phản hồi từ YouTube sang cho AVPlayer (truyền dần, không chờ tải hết).
fn pass(resp: reqwest::Response, ctype: Option<&str>, cache: &str) -> Response {
    let status = StatusCode::from_u16(resp.status().as_u16()).unwrap_or(StatusCode::BAD_GATEWAY);
    let mut b = Response::builder().status(status);
    let h = resp.headers();
    for k in [header::CONTENT_LENGTH, header::CONTENT_RANGE, header::ACCEPT_RANGES] {
        if let Some(v) = h.get(k.as_str()) {
            b = b.header(k.as_str(), v.as_bytes());
        }
    }
    let ct = ctype.map(String::from).or_else(|| {
        h.get(header::CONTENT_TYPE.as_str()).and_then(|v| v.to_str().ok()).map(String::from)
    });
    if let Some(ct) = ct {
        b = b.header(header::CONTENT_TYPE, ct);
    }
    // lỗi (404, 429, 5xx…) không được lưu lại, nếu không ô ảnh trống cả ngày
    b = b.header(header::CACHE_CONTROL, if status.is_success() || status == StatusCode::PARTIAL_CONTENT { cache } else { "no-store" });
    b.body(Body::from_stream(resp.bytes_stream())).unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response())
}

fn m3u8(body: String) -> Response {
    (
        [(header::CONTENT_TYPE, "application/vnd.apple.mpegurl"), (header::CACHE_CONTROL, "no-cache")],
        body,
    )
        .into_response()
}

fn valid_id(id: &str) -> std::result::Result<(), Err> {
    if id.len() == 11 && id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-') {
        Ok(())
    } else {
        std::result::Result::Err(Err(StatusCode::BAD_REQUEST, "id hỏng".into()))
    }
}


// ---------- Tải bền bỉ (giống proxy của Stream Tube) ----------
//
// YouTube từ chối yêu cầu "Range" mở (bytes=a-), bóp băng thông khi tải một lần
// quá lớn, và có lúc cắt kết nối giữa chừng. Trước đây proxy chuyển thẳng một
// phản hồi dài cho AVPlayer, nên sau một lúc video đứng hình rồi báo lỗi. Giờ mỗi
// lần chỉ tải một khoảng nhỏ có giới hạn, thử lại khi lỗi, và lấy link mới khi
// link cũ hết hạn (403).

const FIRST_CHUNK: u64 = 1 << 20; // đoạn đầu nhỏ: mở video và tua nhanh
const CHUNK: u64 = 4 << 20;
/// Link vừa lấy của client TV có thể bị từ chối (403) trong vài giây đầu.
const FRESH_URL_WAIT: std::time::Duration = std::time::Duration::from_secs(8);

enum FetchErr {
    Status(u16),
    Other(anyhow::Error),
}

impl From<reqwest::Error> for FetchErr {
    fn from(e: reqwest::Error) -> Self {
        FetchErr::Other(e.into())
    }
}

/// Một yêu cầu GET đọc hết nội dung. `expect`: số byte phải nhận đủ.
async fn get_bytes(core: &Core, url: &str, ua: Option<&str>, range: Option<(u64, u64)>, expect: Option<u64>) -> std::result::Result<Bytes, FetchErr> {
    let mut rq = core.http.get(url).timeout(std::time::Duration::from_secs(60));
    if let Some(ua) = ua {
        rq = rq.header(header::USER_AGENT, ua);
    }
    if let Some((a, b)) = range {
        rq = rq.header(header::RANGE, format!("bytes={a}-{b}"));
    }
    let resp = rq.send().await?;
    let st = resp.status().as_u16();
    if st >= 400 {
        return std::result::Result::Err(FetchErr::Status(st));
    }
    let body = resp.bytes().await?;
    if let Some(n) = expect {
        if (body.len() as u64) < n {
            return std::result::Result::Err(FetchErr::Other(anyhow!("thiếu dữ liệu: {} / {n} byte", body.len())));
        }
    }
    Ok(body)
}

async fn backoff(attempt: u32) {
    tokio::time::sleep(std::time::Duration::from_millis(300 * (attempt as u64 + 1))).await;
}

/// Tải byte [a, b] của luồng `itag`: thử lại khi lỗi mạng, lấy link mới khi 403.
pub async fn itag_range(core: &Arc<Core>, id: &str, itag: u32, a: u64, b: u64) -> Result<Bytes> {
    let mut refreshed = false;
    let mut last = anyhow!("không tải được dữ liệu video");
    for attempt in 0..7u32 {
        let p = api::player(core, id, false).await?;
        let (url, _, _) = stream_url(&p, itag).ok_or_else(|| anyhow!("không có itag {itag}"))?;
        match get_bytes(core, &with_range(&url, a, b), Some(&ua(core, &p)), None, Some(b - a + 1)).await {
            Ok(x) => return Ok(x),
            std::result::Result::Err(FetchErr::Status(st)) => {
                last = anyhow!("YouTube trả về {st}");
                if st == 403 && api::player_age(core, id).await < FRESH_URL_WAIT {
                    tokio::time::sleep(std::time::Duration::from_millis(500)).await;
                } else if (st == 403 || st == 410) && !refreshed {
                    refreshed = true;
                    crate::tlog!("[proxy] link {id}/{itag} hết hạn, lấy link mới");
                    api::player(core, id, true).await?;
                } else {
                    backoff(attempt).await;
                }
            }
            std::result::Result::Err(FetchErr::Other(e)) => {
                crate::tlog!("[proxy] {id}/{itag} {a}-{b}: {e:#}, thử lại");
                last = e;
                backoff(attempt).await;
            }
        }
    }
    std::result::Result::Err(last)
}

/// Tải nguyên một URL (đoạn HLS, playlist), thử lại vài lần.
async fn url_bytes(core: &Core, url: &str, ua: Option<&str>, range: Option<(u64, u64)>) -> std::result::Result<Bytes, FetchErr> {
    let mut last = FetchErr::Other(anyhow!("không tải được"));
    for attempt in 0..5u32 {
        match get_bytes(core, url, ua, range, range.map(|(a, b)| b - a + 1)).await {
            Ok(x) => return Ok(x),
            std::result::Result::Err(FetchErr::Status(st)) if st == 404 || st == 410 => return std::result::Result::Err(FetchErr::Status(st)),
            std::result::Result::Err(FetchErr::Status(st)) if st == 403 && attempt >= 2 => return std::result::Result::Err(FetchErr::Status(st)),
            std::result::Result::Err(e) => {
                if let FetchErr::Other(ref x) = e {
                    crate::tlog!("[proxy] {}: {x:#}, thử lại", &url[..url.len().min(60)]);
                }
                last = e;
                backoff(attempt).await;
            }
        }
    }
    std::result::Result::Err(last)
}

fn fetch_err(e: FetchErr) -> Err {
    match e {
        FetchErr::Status(st) => Err(StatusCode::from_u16(st).unwrap_or(StatusCode::BAD_GATEWAY), format!("YouTube trả về {st}")),
        FetchErr::Other(e) => e.into(),
    }
}

/// Danh sách phát HLS: lấy từ bộ nhớ nếu đã có (VOD không đổi), không thì tải.
async fn playlist_text(core: &Core, url: &str, ua: Option<&str>) -> std::result::Result<Arc<str>, FetchErr> {
    if let Some((_, t)) = core.playlists.lock().unwrap().iter().find(|(k, _)| k == url) {
        return Ok(t.clone());
    }
    let b = url_bytes(core, url, ua, None).await?;
    let text: Arc<str> = String::from_utf8_lossy(&b).into_owned().into();
    let vod = text.contains("#EXT-X-ENDLIST") || text.contains("#EXT-X-STREAM-INF");
    if vod && text.starts_with("#EXTM3U") && text.len() < 4 << 20 {
        let mut c = core.playlists.lock().unwrap();
        let mut bytes: usize = text.len() + c.iter().map(|(_, t)| t.len()).sum::<usize>();
        while c.len() >= 16 || bytes > 8 << 20 {
            let Some((_, old)) = c.pop_front() else { break };
            bytes -= old.len();
        }
        c.push_back((url.to_string(), text.clone()));
    }
    Ok(text)
}

/// "bytes=a-b" | "bytes=a-" -> (a, b?)
fn parse_range(h: &HeaderMap) -> Option<(u64, Option<u64>)> {
    let v = h.get(header::RANGE)?.to_str().ok()?;
    let r = v.trim().strip_prefix("bytes=")?;
    let (a, b) = r.split(',').next()?.split_once('-')?;
    let a: u64 = a.trim().parse().ok()?;
    let b = b.trim();
    Some((a, if b.is_empty() { None } else { Some(b.parse().ok()?) }))
}

// ---------- Truyền dần (giống serve_pass/serve của Stream Tube) ----------
//
// Gửi header cho AVPlayer ngay khi YouTube trả lời, rồi chuyển tiếp từng phần dữ
// liệu khi nó tới. Trước đây proxy đợi tải xong cả đoạn mới trả lời: mạng chậm thì
// AVPlayer chờ quá lâu, bỏ yêu cầu, tua thất bại và nhảy về chỗ cũ. Đứt giữa chừng
// thì tải tiếp đúng từ byte đang dở; link hết hạn thì lấy link mới.

#[derive(Clone)]
enum Src {
    Itag { id: String, itag: u32 },
    Url { url: String, ua: Option<String> },
}

type Tx = tokio::sync::mpsc::Sender<std::result::Result<Bytes, std::io::Error>>;

/// Mở yêu cầu cho byte [pos, end], thử lại tới khi có phản hồi 2xx.
async fn open(core: &Arc<Core>, src: &Src, pos: u64, end: Option<u64>, refreshed: &mut bool) -> Result<reqwest::Response> {
    let mut last = anyhow!("không tải được");
    for attempt in 0..6u32 {
        let rq = match src {
            Src::Itag { id, itag } => {
                let p = api::player(core, id, false).await?;
                let (url, _, _) = stream_url(&p, *itag).ok_or_else(|| anyhow!("không có itag {itag}"))?;
                let e = end.ok_or_else(|| anyhow!("thiếu điểm cuối"))?;
                core.http.get(with_range(&url, pos, e)).header(header::USER_AGENT, ua(core, &p))
            }
            Src::Url { url, ua } => {
                let mut rq = core.http.get(url);
                if let Some(u) = ua {
                    rq = rq.header(header::USER_AGENT, u.as_str());
                }
                if pos > 0 || end.is_some() {
                    let r = match end {
                        Some(e) => format!("bytes={pos}-{e}"),
                        None => format!("bytes={pos}-"),
                    };
                    rq = rq.header(header::RANGE, r);
                }
                rq
            }
        };
        match rq.send().await {
            Ok(r) if r.status().is_success() => return Ok(r),
            Ok(r) => {
                let st = r.status().as_u16();
                last = anyhow!("YouTube trả về {st}");
                crate::tlog!("[proxy] {st} khi mở {pos}-{end:?} (lần {attempt})");
                if st == 404 || st == 416 {
                    break;
                }
                if let Src::Itag { id, .. } = src {
                    if st == 403 && api::player_age(core, id).await < FRESH_URL_WAIT {
                        tokio::time::sleep(std::time::Duration::from_millis(500)).await;
                        continue;
                    }
                    if (st == 403 || st == 410) && !*refreshed {
                        *refreshed = true;
                        crate::tlog!("[proxy] link {id} hết hạn, lấy link mới");
                        api::player(core, id, true).await?;
                        continue;
                    }
                }
                backoff(attempt).await;
            }
            std::result::Result::Err(e) => {
                crate::tlog!("[proxy] lỗi mạng khi mở {pos}-{end:?}: {e}");
                last = e.into();
                backoff(attempt).await;
            }
        }
    }
    std::result::Result::Err(last)
}

/// Chuyển byte [start, end] cho AVPlayer. Luồng itag: tải từng khúc có giới hạn
/// (YouTube bóp băng thông với yêu cầu lớn). Đứt giữa chừng: tải tiếp từ chỗ dở.
async fn pump(core: Arc<Core>, src: Src, mut first: Option<reqwest::Response>, start: u64, end: u64, tx: Tx) {
    let mut pos = start;
    let mut refreshed = false;
    let mut fails = 0u32;
    let mut first_chunk = true;
    while pos <= end {
        let resp = match first.take() {
            Some(r) => r,
            None => {
                let stop = match src {
                    Src::Itag { .. } => pos.saturating_add(if first_chunk { FIRST_CHUNK } else { CHUNK } - 1).min(end),
                    Src::Url { .. } => end,
                };
                match open(&core, &src, pos, Some(stop), &mut refreshed).await {
                    Ok(r) => r,
                    std::result::Result::Err(e) => {
                        crate::tlog!("[proxy] bỏ cuộc tại byte {pos}: {e:#}");
                        let _ = tx.send(std::result::Result::Err(std::io::Error::other(e.to_string()))).await;
                        return;
                    }
                }
            }
        };
        first_chunk = false;
        // Url: máy chủ bỏ qua Range (trả 200 từ đầu) thì bỏ phần đã gửi
        let mut skip = if matches!(src, Src::Url { .. }) && resp.status().as_u16() == 200 && pos > 0 { pos } else { 0 };
        let mut body = resp.bytes_stream();
        let before = pos;
        loop {
            match body.next().await {
                Some(Ok(mut b)) => {
                    if skip > 0 {
                        let k = skip.min(b.len() as u64);
                        skip -= k;
                        b = b.slice(k as usize..);
                        if b.is_empty() {
                            continue;
                        }
                    }
                    if pos + b.len() as u64 > end + 1 {
                        b = b.slice(..(end + 1 - pos) as usize);
                    }
                    throttle(b.len()).await;
                    pos += b.len() as u64;
                    if tx.send(Ok(b)).await.is_err() {
                        return; // AVPlayer đã đóng kết nối (tua, đổi chất lượng)
                    }
                    if pos > end {
                        break;
                    }
                }
                Some(std::result::Result::Err(e)) => {
                    crate::tlog!("[proxy] đứt ở byte {pos}/{end}: {e}, tải tiếp");
                    break;
                }
                None => break,
            }
        }
        if pos == before {
            fails += 1;
            if fails > 6 {
                let _ = tx.send(std::result::Result::Err(std::io::Error::other("hết lượt thử"))).await;
                return;
            }
            backoff(fails).await;
        } else {
            fails = 0;
        }
    }
}

fn channel_body(rx: tokio::sync::mpsc::Receiver<std::result::Result<Bytes, std::io::Error>>) -> Body {
    Body::from_stream(futures::stream::unfold(rx, |mut rx| async move { rx.recv().await.map(|x| (x, rx)) }))
}


// ---------- Ảnh ----------

#[derive(Deserialize)]
struct ThumbQ {
    s: Option<String>,
}

async fn thumb(State(core): S, Path(id): Path<String>, Query(q): Query<ThumbQ>) -> R {
    valid_id(&id)?;
    let size = match q.s.as_deref() {
        Some("hq") => "hqdefault",
        Some("max") => "maxresdefault",
        _ => "mqdefault",
    };
    let resp = fetch_img(&core, &format!("https://i.ytimg.com/vi/{id}/{size}.jpg")).await?;
    Ok(pass(resp, None, "public, max-age=86400"))
}

#[derive(Deserialize)]
struct UQ {
    u: String,
}

/// Ảnh: thử lại khi lỗi mạng / kết nối cũ / 5xx (xem `send_retry`).
async fn fetch_img(core: &Core, url: &str) -> Result<reqwest::Response> {
    let r = crate::send_retry(core.http.get(url).timeout(std::time::Duration::from_secs(12))).await;
    match r {
        Ok(r) => {
            if !r.status().is_success() {
                crate::tlog!("[ảnh] {} {}", r.status().as_u16(), url.split('?').next().unwrap_or(""));
            }
            Ok(r)
        }
        std::result::Result::Err(e) => {
            crate::tlog!("[ảnh] lỗi {}: {e}", url.split('?').next().unwrap_or(""));
            std::result::Result::Err(e.into())
        }
    }
}

async fn img(State(core): S, Query(q): Query<UQ>) -> R {
    let u = parse_allowed(&q.u)?;
    let resp = fetch_img(&core, u.as_str()).await?;
    Ok(pass(resp, None, "public, max-age=86400"))
}

// ---------- HLS gốc của YouTube ----------

fn attr<'a>(line: &'a str, key: &str) -> Option<&'a str> {
    let k = format!("{key}=");
    let mut rest = line;
    while let Some(i) = rest.find(&k) {
        // bảo đảm là tên thuộc tính trọn vẹn
        let ok = i == 0 || matches!(rest.as_bytes()[i - 1], b',' | b':');
        let v = &rest[i + k.len()..];
        if ok {
            if let Some(stripped) = v.strip_prefix('"') {
                return stripped.find('"').map(|j| &stripped[..j]);
            }
            return Some(v.split(',').next().unwrap_or(v));
        }
        rest = v;
    }
    None
}

fn rewrite_uri_attr(line: &str, f: impl Fn(&str) -> String) -> String {
    if let Some(i) = line.find("URI=\"") {
        let s = i + 5;
        if let Some(j) = line[s..].find('"') {
            let uri = &line[s..s + j];
            return format!("{}{}{}", &line[..s], f(uri), &line[s + j..]);
        }
    }
    line.to_string()
}

fn abs(base: &Url, u: &str) -> String {
    base.join(u).map(|x| x.to_string()).unwrap_or_else(|_| u.to_string())
}

fn enc(s: &str) -> String {
    urlencoding::encode(s).into_owned()
}

/// Như `select_master` của Stream Tube: chỉ giữ MỘT biến thể (H.264 cao nhất không quá q,
/// ưu tiên 30 fps vì iPad Air 1 giải mã 60 fps rất nặng) và đúng một luồng tiếng của nó.
/// AVPlayer không tự nhảy giữa các biến thể nên không bị đứng hình, quay về đầu.
pub fn rewrite_master(text: &str, base: &Url, id: &str, q: u32) -> String {
    let mut header = Vec::new();
    let mut medias: Vec<String> = Vec::new();
    let mut variants: Vec<(String, String)> = Vec::new();
    let mut pending: Option<String> = None;
    for line in text.lines() {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        if let Some(inf) = pending.take() {
            if !line.starts_with('#') {
                variants.push((inf, line.to_string()));
                continue;
            }
        }
        if line.starts_with("#EXT-X-STREAM-INF") {
            pending = Some(line.to_string());
        } else if line.starts_with("#EXT-X-I-FRAME-STREAM-INF") {
        } else if line.starts_with("#EXT-X-MEDIA") {
            medias.push(line.to_string());
        } else if line.starts_with('#') {
            header.push(line.to_string());
        }
    }
    let class = |l: &str| {
        let res = attr(l, "RESOLUTION").unwrap_or("");
        let (w, h) = res.split_once('x').map(|(a, b)| (a.parse().unwrap_or(0), b.parse().unwrap_or(0))).unwrap_or((0, 0));
        api::quality(w, h)
    };
    let avc = |l: &str| attr(l, "CODECS").is_none_or(|c| c.contains("avc1"));
    let fps = |l: &str| attr(l, "FRAME-RATE").and_then(|f| f.parse::<f64>().ok()).unwrap_or(30.0);
    let bw = |l: &str| attr(l, "BANDWIDTH").and_then(|b| b.parse::<u64>().ok()).unwrap_or(0);
    let any_avc = variants.iter().any(|v| avc(&v.0));
    let usable: Vec<&(String, String)> = variants.iter().filter(|v| avc(&v.0) || !any_avc).collect();
    let fits: Vec<&&(String, String)> = usable.iter().filter(|v| class(&v.0) <= q).collect();
    let chosen = if fits.is_empty() {
        usable.iter().min_by_key(|v| (class(&v.0), bw(&v.0))).copied()
    } else {
        fits.into_iter()
            .max_by_key(|v| (class(&v.0), fps(&v.0) <= 31.0, std::cmp::Reverse(bw(&v.0))))
            .copied()
    };
    let mut out = header.join("\n");
    let Some((inf, uri)) = chosen else {
        out.push('\n');
        return out;
    };
    if let Some(group) = attr(inf, "AUDIO") {
        let in_group: Vec<&String> = medias
            .iter()
            .filter(|m| attr(m, "TYPE") == Some("AUDIO") && attr(m, "GROUP-ID") == Some(group))
            .collect();
        let primary_idx = in_group
            .iter()
            .position(|m| m.contains("acont=original") || m.contains("acont%3Doriginal"))
            .or_else(|| in_group.iter().position(|m| attr(m, "DEFAULT") == Some("YES")))
            .unwrap_or(0);
        let mut seen_names: Vec<String> = Vec::new();
        let mut emit_audio = |m: &str, primary: bool| {
            let name = attr(m, "NAME").unwrap_or("").to_string();
            if !name.is_empty() && seen_names.iter().any(|n| n == &name) {
                return;
            }
            if !name.is_empty() {
                seen_names.push(name);
            }
            let m = if primary {
                m.replace("DEFAULT=NO", "DEFAULT=YES").replace("AUTOSELECT=NO", "AUTOSELECT=YES")
            } else {
                m.replace("DEFAULT=YES", "DEFAULT=NO").replace("AUTOSELECT=YES", "AUTOSELECT=NO")
            };
            out.push('\n');
            out.push_str(&rewrite_uri_attr(&m, |u| format!("/hlsm/{id}?u={}", enc(&abs(base, u)))));
        };
        if let Some(m) = in_group.get(primary_idx) {
            emit_audio(m, true);
        }
        for (i, m) in in_group.iter().enumerate() {
            if i != primary_idx {
                emit_audio(m, false);
            }
        }
    }
    out.push('\n');
    out.push_str(inf);
    out.push('\n');
    out.push_str(&format!("/hlsm/{id}?u={}", enc(&abs(base, uri))));
    out.push('\n');
    out
}

pub fn rewrite_media(text: &str, base: &Url, id: &str) -> String {
    let seg = |u: &str| format!("/seg/{id}?u={}", enc(&abs(base, u)));
    let mut out = String::with_capacity(text.len() * 2);
    for line in text.lines() {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        if line.starts_with('#') {
            if line.starts_with("#EXT-X-MAP") || line.starts_with("#EXT-X-KEY") {
                out.push_str(&rewrite_uri_attr(line, seg));
            } else {
                out.push_str(line);
            }
        } else {
            out.push_str(&seg(line));
        }
        out.push('\n');
    }
    out
}

#[derive(Deserialize)]
struct QQ {
    q: Option<u32>,
}

async fn hls_master(State(core): S, Path(id): Path<String>, Query(qq): Query<QQ>) -> R {
    valid_id(&id)?;
    let mut text = None;
    let mut src = String::new();
    for attempt in 0..2 {
        let refresh = attempt > 0;
        let (url, ua_str) = match crate::hlsclient::manifest(&core, &id, refresh).await {
            Ok(m) => (m.url, Some(m.ua.to_string())),
            std::result::Result::Err(e) => {
                let Ok(p) = api::player(&core, &id, refresh).await else { return std::result::Result::Err(e.into()) };
                let Some(u) = p.hls_manifest_url.clone() else { return std::result::Result::Err(e.into()) };
                (u, Some(ua(&core, &p)))
            }
        };
        src = url;
        match playlist_text(&core, &src, ua_str.as_deref()).await {
            Ok(t) => {
                text = Some(t);
                break;
            }
            std::result::Result::Err(e) if attempt > 0 => return std::result::Result::Err(fetch_err(e)),
            std::result::Result::Err(_) => continue,
        }
    }
    let text = text.ok_or_else(|| anyhow!("không tải được HLS"))?;
    let base = Url::parse(&src).map_err(|e| anyhow!(e))?;
    let master = rewrite_master(&text, &base, &id, qq.q.unwrap_or(720));
    let subs = match api::player(&core, &id, false).await {
        Ok(p) => subtitle_media(&id, &p),
        std::result::Result::Err(_) => String::new(),
    };
    Ok(m3u8(attach_subs(&master, &subs)))
}

/// UA khi tải danh sách/đoạn HLS: cùng UA với client đã lấy danh sách phát.
async fn hls_ua(core: &Arc<Core>, id: &str) -> Option<String> {
    if let Some(u) = crate::hlsclient::ua_for(id) {
        return Some(u.to_string());
    }
    api::player(core, id, false).await.ok().map(|p| ua(core, &p))
}

async fn hls_media(State(core): S, Path(id): Path<String>, Query(q): Query<UQ>) -> R {
    valid_id(&id)?;
    let u = parse_allowed(&q.u)?;
    let ua = hls_ua(&core, &id).await;
    let text = playlist_text(&core, u.as_str(), ua.as_deref()).await.map_err(fetch_err)?;
    Ok(m3u8(rewrite_media(&text, &u, &id)))
}

async fn hls_seg(State(core): S, Path(id): Path<String>, Query(q): Query<UQ>, h: HeaderMap) -> R {
    valid_id(&id)?;
    let u = parse_allowed(&q.u)?;
    let src = Src::Url { url: u.to_string(), ua: hls_ua(&core, &id).await };
    let range = parse_range(&h);
    let (a, b) = range.unwrap_or((0, None));
    let mut refreshed = false;
    let first = open(&core, &src, a, b, &mut refreshed).await?;
    let hd = first.headers();
    let len: Option<u64> = hd.get(header::CONTENT_LENGTH).and_then(|v| v.to_str().ok()).and_then(|v| v.parse().ok());
    let ctype = hd.get(header::CONTENT_TYPE).and_then(|v| v.to_str().ok()).unwrap_or("video/mp4").to_string();
    let crange = hd.get(header::CONTENT_RANGE).and_then(|v| v.to_str().ok()).map(String::from);
    let upstream_partial = first.status().as_u16() == 206;
    let Some(len) = len.filter(|n| *n > 0) else {
        // không biết độ dài hoặc đoạn rỗng: chuyển thẳng
        return Ok(pass(first, None, "max-age=3600"));
    };
    if range.is_some() && !upstream_partial {
        // YouTube bỏ qua Range: trả nguyên tệp, AVPlayer tự xử lý
        return Ok(pass(first, None, "max-age=3600"));
    }
    let end = a + len - 1;
    let (tx, rx) = tokio::sync::mpsc::channel(4);
    tokio::spawn(pump(core.clone(), src, Some(first), a, end, tx));
    let mut rb = Response::builder()
        .header(header::CONTENT_TYPE, ctype)
        .header(header::CONTENT_LENGTH, len.to_string())
        .header(header::CACHE_CONTROL, "max-age=3600");
    rb = match (upstream_partial, crange) {
        (true, Some(cr)) => rb.status(StatusCode::PARTIAL_CONTENT).header(header::CONTENT_RANGE, cr),
        _ => rb.status(StatusCode::OK),
    };
    Ok(rb.body(channel_body(rx)).unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response()))
}

/// Chỉ để thử: TUBE_THROTTLE_KBPS giả lập mạng chậm (chia chung băng thông cho mọi đoạn).
async fn throttle(len: usize) {
    static RATE: std::sync::OnceLock<Option<f64>> = std::sync::OnceLock::new();
    static NEXT: std::sync::Mutex<Option<std::time::Instant>> = std::sync::Mutex::new(None);
    let Some(kbps) = *RATE.get_or_init(|| std::env::var("TUBE_THROTTLE_KBPS").ok().and_then(|v| v.parse().ok())) else { return };
    let dur = std::time::Duration::from_secs_f64(len as f64 * 8.0 / (kbps * 1000.0));
    let done = {
        let mut n = NEXT.lock().unwrap();
        let now = std::time::Instant::now();
        let start = n.filter(|t| *t > now).unwrap_or(now);
        let end = start + dur;
        *n = Some(end);
        end
    };
    tokio::time::sleep_until(done.into()).await;
}


// ---------- DASH -> HLS ----------

async fn dash_master(State(core): S, Path(id): Path<String>, Query(qq): Query<QQ>) -> R {
    valid_id(&id)?;
    let p = api::player(&core, &id, false).await?;
    let (vids, audio) = dash::pick(&p, qq.q.unwrap_or(720)).ok_or_else(|| anyhow!("không có luồng DASH H.264"))?;
    Ok(m3u8(attach_subs(&dash::master(&id, &vids, audio), &subtitle_media(&id, &p))))
}

/// URL của một luồng theo itag (hình hoặc tiếng).
/// (url, khoảng byte init, khoảng byte index)
type StreamUrl = (String, Option<(u64, u64)>, Option<(u64, u64)>);

fn stream_url(p: &VideoPlayer, itag: u32) -> Option<StreamUrl> {
    let r = |x: &Option<std::ops::Range<u32>>| x.as_ref().map(|r| (r.start as u64, r.end as u64));
    if let Some(v) = p.video_only_streams.iter().chain(p.video_streams.iter()).find(|v| v.itag == itag) {
        return Some((v.url.clone(), r(&v.init_range), r(&v.index_range)));
    }
    p.audio_streams.iter().find(|a| a.itag == itag).map(|a| (a.url.clone(), r(&a.init_range), r(&a.index_range)))
}

fn with_range(url: &str, a: u64, b: u64) -> String {
    format!("{url}{}range={a}-{b}", if url.contains('?') { '&' } else { '?' })
}

async fn get_index(core: &Arc<Core>, id: &str, itag: u32) -> Result<Arc<dash::Index>> {
    let key = format!("{id}/{itag}");
    if let Some(x) = core.dash_index.lock().await.get(&key) {
        return Ok(x.clone());
    }
    let p = api::player(core, id, false).await?;
    let (url, init, index) = stream_url(&p, itag).ok_or_else(|| anyhow!("không có itag {itag}"))?;
    let (Some(init), Some(index)) = (init, index) else { bail!("luồng không có sidx") };
    let _ = url;
    let buf = itag_range(core, id, itag, index.0, index.1).await?;
    let segs = dash::parse_sidx(&buf, index.0)?;
    let idx = Arc::new(dash::Index { init, segs });
    let mut map = core.dash_index.lock().await;
    if map.len() > 30 {
        map.clear();
    }
    map.insert(key, idx.clone());
    Ok(idx)
}

async fn dash_media(State(core): S, Path((id, itag)): Path<(String, u32)>) -> R {
    valid_id(&id)?;
    let idx = get_index(&core, &id, itag).await?;
    Ok(m3u8(dash::media(&id, itag, &idx)))
}

async fn dash_seg(State(core): S, Path((id, itag, range)): Path<(String, u32, String)>) -> R {
    valid_id(&id)?;
    let (a, b) = range
        .split_once('-')
        .and_then(|(a, b)| Some((a.parse::<u64>().ok()?, b.parse::<u64>().ok()?)))
        .filter(|(a, b)| b >= a && b - a < 64 << 20)
        .ok_or_else(|| Err(StatusCode::BAD_REQUEST, "khoảng byte hỏng".into()))?;
    let src = Src::Itag { id: id.clone(), itag };
    let mut refreshed = false;
    let first = open(&core, &src, a, Some(b), &mut refreshed).await?;
    let (tx, rx) = tokio::sync::mpsc::channel(4);
    tokio::spawn(pump(core.clone(), src, Some(first), a, b, tx));
    Ok(Response::builder()
        .header(header::CONTENT_TYPE, "video/mp4")
        .header(header::CONTENT_LENGTH, (b - a + 1).to_string())
        .header(header::CACHE_CONTROL, "max-age=3600")
        .body(channel_body(rx))
        .unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response()))
}

// ---------- MP4 liền ----------

/// Tổng số byte của luồng: từ thông tin luồng, không có thì hỏi YouTube 1 byte.
pub async fn stream_len(core: &Arc<Core>, id: &str, itag: u32) -> Result<u64> {
    let p = api::player(core, id, false).await?;
    let size = p
        .video_streams
        .iter()
        .chain(p.video_only_streams.iter())
        .find(|v| v.itag == itag)
        .and_then(|v| v.size)
        .or_else(|| p.audio_streams.iter().find(|a| a.itag == itag).map(|a| a.size));
    if let Some(n) = size.filter(|n| *n > 0) {
        return Ok(n);
    }
    let (url, _, _) = stream_url(&p, itag).ok_or_else(|| anyhow!("không có itag {itag}"))?;
    let resp = core.http.get(&url).header(header::USER_AGENT, ua(core, &p)).header(header::RANGE, "bytes=0-0").send().await?;
    resp.headers()
        .get(header::CONTENT_RANGE)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.rsplit('/').next()?.trim().parse().ok())
        .ok_or_else(|| anyhow!("không biết kích thước luồng"))
}

/// MP4/M4A liền. AVPlayer hay xin cả tệp (bytes=0-); proxy trả đúng khoảng đó
/// nhưng tải từ YouTube từng đoạn nhỏ, mỗi đoạn tự thử lại.
async fn raw(State(core): S, Path((id, itag)): Path<(String, u32)>, h: HeaderMap) -> R {
    valid_id(&id)?;
    let total = stream_len(&core, &id, itag).await?;
    let p = api::player(&core, &id, false).await?;
    let ctype = if p.audio_streams.iter().any(|a| a.itag == itag) { "audio/mp4" } else { "video/mp4" };
    let range = parse_range(&h);
    let (start, end) = match range {
        Some((a, b)) => (a, b.unwrap_or(total - 1).min(total - 1)),
        None => (0, total - 1),
    };
    if start >= total || end < start {
        return Ok(Response::builder()
            .status(StatusCode::RANGE_NOT_SATISFIABLE)
            .header(header::CONTENT_RANGE, format!("bytes */{total}"))
            .body(Body::empty())
            .unwrap_or_else(|_| StatusCode::RANGE_NOT_SATISFIABLE.into_response()));
    }
    let (tx, rx) = tokio::sync::mpsc::channel(4);
    tokio::spawn(pump(core.clone(), Src::Itag { id: id.clone(), itag }, None, start, end, tx));
    let stream = channel_body(rx);
    let mut b = Response::builder()
        .header(header::CONTENT_TYPE, ctype)
        .header(header::ACCEPT_RANGES, "bytes")
        .header(header::CONTENT_LENGTH, (end - start + 1).to_string())
        .header(header::CACHE_CONTROL, "no-cache");
    b = if range.is_some() {
        b.status(StatusCode::PARTIAL_CONTENT).header(header::CONTENT_RANGE, format!("bytes {start}-{end}/{total}"))
    } else {
        b.status(StatusCode::OK)
    };
    Ok(b.body(stream).unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response()))
}

// ---------- DeArrow ----------

#[derive(Deserialize)]
struct TQ {
    t: f64,
}

async fn dthumb(State(core): S, Path(id): Path<String>, Query(q): Query<TQ>) -> R {
    valid_id(&id)?;
    let resp = fetch(&core, &services::dearrow_thumb_url(&id, q.t), None, None).await?;
    if !resp.status().is_success() {
        return Ok(StatusCode::NOT_FOUND.into_response());
    }
    Ok(pass(resp, None, "public, max-age=86400"))
}

/// Ảnh kênh theo mã kênh (UC… hoặc @handle), cho các mục không kèm ảnh kênh.
async fn cavatar(State(core): S, Path(id): Path<String>) -> R {
    let ok = id.len() <= 100 && (id.starts_with("UC") || id.starts_with('@')) && !id.contains('/');
    if !ok {
        return Ok(StatusCode::BAD_REQUEST.into_response());
    }
    let Some(u) = crate::web::channel_avatar(&core, &id).await? else {
        return Ok(StatusCode::NOT_FOUND.into_response());
    };
    let resp = fetch_img(&core, &u).await?;
    if !resp.status().is_success() {
        return Ok(StatusCode::NOT_FOUND.into_response());
    }
    Ok(pass(resp, None, "public, max-age=604800"))
}

// ---------- Phụ đề ----------

/// Chọn phụ đề để đưa vào HLS: phụ đề do người làm trước, sau đó phụ đề tự động; tối đa 12.
pub fn pick_subs(p: &VideoPlayer) -> Vec<usize> {
    let mut idx: Vec<usize> = (0..p.subtitles.len()).collect();
    idx.sort_by_key(|i| p.subtitles[*i].auto_generated);
    idx.truncate(12);
    idx
}

/// Các dòng EXT-X-MEDIA cho phụ đề (rỗng nếu không có).
pub fn subtitle_media(id: &str, p: &VideoPlayer) -> String {
    if p.details.is_live || p.details.duration == 0 {
        return String::new();
    }
    let mut s = String::new();
    for i in pick_subs(p) {
        let sub = &p.subtitles[i];
        let name = format!("{}{}", sub.lang_name, if sub.auto_generated { " (tự động)" } else { "" }).replace('"', "'");
        s.push_str(&format!(
            "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"subs\",NAME=\"{name}\",LANGUAGE=\"{}\",DEFAULT=NO,AUTOSELECT=NO,FORCED=NO,URI=\"/subs/{id}/{i}.m3u8\"\n",
            sub.lang.replace('"', "")
        ));
    }
    s
}

/// Thêm SUBTITLES="subs" vào mọi dòng EXT-X-STREAM-INF.
pub fn attach_subs(master: &str, media: &str) -> String {
    if media.is_empty() {
        return master.to_string();
    }
    let mut out = String::new();
    let mut inserted = false;
    for line in master.lines() {
        if line.starts_with("#EXT-X-STREAM-INF") {
            if !inserted {
                out.push_str(media);
                inserted = true;
            }
            out.push_str(line);
            out.push_str(",SUBTITLES=\"subs\"\n");
        } else {
            out.push_str(line);
            out.push('\n');
        }
    }
    out
}

async fn subs(State(core): S, Path((id, file)): Path<(String, String)>) -> R {
    valid_id(&id)?;
    let (n, ext) = file.split_once('.').ok_or_else(|| Err(StatusCode::NOT_FOUND, "tệp hỏng".into()))?;
    let i: usize = n.parse().map_err(|_| Err(StatusCode::NOT_FOUND, "tệp hỏng".into()))?;
    let p = api::player(&core, &id, false).await?;
    let sub = p.subtitles.get(i).ok_or_else(|| Err(StatusCode::NOT_FOUND, "không có phụ đề".into()))?;
    let dur = p.details.duration.max(1);
    if ext == "m3u8" {
        return Ok(m3u8(format!(
            "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:{dur}\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXTINF:{dur}.0,\n/subs/{id}/{i}.vtt\n#EXT-X-ENDLIST\n"
        )));
    }
    let mut url = Url::parse(&sub.url).map_err(|e| anyhow!(e))?;
    let pairs: Vec<(String, String)> =
        url.query_pairs().filter(|(k, _)| k != "fmt").map(|(k, v)| (k.into_owned(), v.into_owned())).collect();
    url.query_pairs_mut().clear().extend_pairs(pairs).append_pair("fmt", "vtt");
    let resp = fetch(&core, url.as_str(), Some(&ua(&core, &p)), None).await?;
    let text = resp.text().await.map_err(|e| anyhow!(e))?;
    Ok((
        [(header::CONTENT_TYPE, "text/vtt; charset=utf-8"), (header::CACHE_CONTROL, "max-age=3600")],
        fix_vtt(&text),
    )
        .into_response())
}

/// iOS cần dòng X-TIMESTAMP-MAP ngay sau "WEBVTT" để khớp phụ đề với video HLS.
pub fn fix_vtt(text: &str) -> String {
    let body = text.trim_start_matches('\u{feff}');
    let mut lines = body.lines();
    let first = lines.next().unwrap_or("");
    let first = if first.starts_with("WEBVTT") { first } else { "WEBVTT" };
    let rest: Vec<&str> = if body.starts_with("WEBVTT") { lines.collect() } else { body.lines().collect() };
    let mut out = format!("{first}\nX-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000\n");
    for l in rest {
        if l.starts_with("X-TIMESTAMP-MAP") {
            continue;
        }
        out.push_str(l);
        out.push('\n');
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn master_filter() {
        let txt = "#EXTM3U\n#EXT-X-INDEPENDENT-SEGMENTS\n\
#EXT-X-STREAM-INF:BANDWIDTH=300000,CODECS=\"avc1.4d4015,mp4a.40.2\",RESOLUTION=426x240\n\
https://manifest.googlevideo.com/a/240/index.m3u8\n\
#EXT-X-STREAM-INF:BANDWIDTH=3000000,CODECS=\"avc1.4d401f,mp4a.40.2\",RESOLUTION=1280x720\n\
/b/720/index.m3u8\n\
#EXT-X-STREAM-INF:BANDWIDTH=6000000,CODECS=\"avc1.640028,mp4a.40.2\",RESOLUTION=1920x1080\n\
/b/1080/index.m3u8\n\
#EXT-X-STREAM-INF:BANDWIDTH=6000000,CODECS=\"vp09.00.40.08,mp4a.40.2\",RESOLUTION=1920x1080\n\
/b/vp9/index.m3u8\n";
        let base = Url::parse("https://manifest.googlevideo.com/api/manifest/hls_variant/x").unwrap();
        let out = rewrite_master(txt, &base, "abcdefghijk", 720);
        assert!(!out.contains("1080"));
        assert!(!out.contains("vp09"));
        assert!(out.contains("1280x720") && !out.contains("426x240"), "chỉ giữ một biến thể");
        assert!(out.contains("/hlsm/abcdefghijk?u=https%3A%2F%2Fmanifest.googlevideo.com%2Fb%2F720%2Findex.m3u8"));
    }

    #[test]
    fn master_one_audio() {
        let txt = "#EXTM3U\n\
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"English\",DEFAULT=YES,AUTOSELECT=YES,URI=\"/dub.m3u8\"\n\
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"English\",DEFAULT=NO,AUTOSELECT=NO,URI=\"/dub2.m3u8\"\n\
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"Vietnamese (original)\",DEFAULT=NO,AUTOSELECT=NO,URI=\"/orig/acont=original/x.m3u8\"\n\
#EXT-X-STREAM-INF:BANDWIDTH=3000000,CODECS=\"avc1.4d401f\",RESOLUTION=1280x720,AUDIO=\"a\"\n/v.m3u8\n";
        let base = Url::parse("https://manifest.googlevideo.com/x").unwrap();
        let out = rewrite_master(txt, &base, "abcdefghijk", 720);
        assert!(out.contains("acont%3Doriginal"));
        assert!(out.contains("NAME=\"Vietnamese (original)\",DEFAULT=YES,AUTOSELECT=YES"));
        assert!(out.contains("NAME=\"English\",DEFAULT=NO,AUTOSELECT=NO"));
        assert!(!out.contains("dub2.m3u8"));
    }

    #[test]
    fn master_prefers_30fps() {
        let txt = "#EXTM3U\n\
#EXT-X-STREAM-INF:BANDWIDTH=5000000,CODECS=\"avc1.4d4020,mp4a.40.2\",RESOLUTION=1280x720,FRAME-RATE=60\n/v60.m3u8\n\
#EXT-X-STREAM-INF:BANDWIDTH=3000000,CODECS=\"avc1.4d401f,mp4a.40.2\",RESOLUTION=1280x720,FRAME-RATE=30\n/v30.m3u8\n";
        let base = Url::parse("https://manifest.googlevideo.com/x").unwrap();
        let out = rewrite_master(txt, &base, "abcdefghijk", 720);
        assert!(out.contains("v30") && !out.contains("v60"));
    }

    #[test]
    fn media_rewrite() {
        let txt = "#EXTM3U\n#EXT-X-TARGETDURATION:5\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:5.0,\nhttps://rr1---sn-x.googlevideo.com/videoplayback/sq/0\n#EXT-X-ENDLIST\n";
        let base = Url::parse("https://manifest.googlevideo.com/p/index.m3u8").unwrap();
        let out = rewrite_media(txt, &base, "abcdefghijk");
        assert!(out.contains("#EXT-X-MAP:URI=\"/seg/abcdefghijk?u=https%3A%2F%2Fmanifest.googlevideo.com%2Fp%2Finit.mp4\""));
        assert!(out.contains("\n/seg/abcdefghijk?u=https%3A%2F%2Frr1---sn-x.googlevideo.com%2Fvideoplayback%2Fsq%2F0\n"));
        assert!(out.ends_with("#EXT-X-ENDLIST\n"));
    }

    #[test]
    fn subs_attach_and_vtt() {
        let m = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=1x1\n/a.m3u8\n";
        let out = attach_subs(m, "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"subs\",URI=\"x\"\n");
        assert!(out.contains("RESOLUTION=1x1,SUBTITLES=\"subs\"\n/a.m3u8"));
        assert!(out.find("TYPE=SUBTITLES").unwrap() < out.find("STREAM-INF").unwrap());
        let v = fix_vtt("WEBVTT\nKind: captions\n\n00:00.000 --> 00:01.000\nxin chào\n");
        assert!(v.starts_with("WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000\nKind: captions"));
    }

    #[test]
    fn hosts() {
        assert!(allowed_host(&Url::parse("https://rr3---sn-abc.googlevideo.com/x").unwrap()));
        assert!(allowed_host(&Url::parse("https://yt3.ggpht.com/x").unwrap()));
        assert!(!allowed_host(&Url::parse("https://evil.com/x").unwrap()));
        assert!(!allowed_host(&Url::parse("http://rr3.googlevideo.com/x").unwrap()));
        assert!(!allowed_host(&Url::parse("https://googlevideo.com.evil.com/x").unwrap()));
    }
}
