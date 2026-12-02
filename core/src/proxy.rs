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
use axum::body::Body;
use axum::extract::{Path, Query, State};
use axum::http::{header, HeaderMap, HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::Router;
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
        .route("/subs/:id/:file", get(subs))
        .with_state(core)
}

struct Err(StatusCode, String);
impl IntoResponse for Err {
    fn into_response(self) -> Response {
        eprintln!("[proxy] {} {}", self.0, self.1);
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
    b = b.header(header::CACHE_CONTROL, cache);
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
    let resp = fetch(&core, &format!("https://i.ytimg.com/vi/{id}/{size}.jpg"), None, None).await?;
    Ok(pass(resp, None, "public, max-age=86400"))
}

#[derive(Deserialize)]
struct UQ {
    u: String,
}

async fn img(State(core): S, Query(q): Query<UQ>) -> R {
    let u = parse_allowed(&q.u)?;
    let resp = fetch(&core, u.as_str(), None, None).await?;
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

/// Lọc master playlist: chỉ giữ biến thể H.264 không vượt quá q, cao nhất đứng đầu.
pub fn rewrite_master(text: &str, base: &Url, id: &str, q: u32) -> String {
    let mut header = Vec::new();
    let mut variants: Vec<(u32, bool, String, String)> = Vec::new();
    let mut pending: Option<String> = None;
    for line in text.lines() {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        if let Some(inf) = pending.take() {
            if !line.starts_with('#') {
                let res = attr(&inf, "RESOLUTION").unwrap_or("");
                let (w, h) = res.split_once('x').map(|(a, b)| (a.parse().unwrap_or(0), b.parse().unwrap_or(0))).unwrap_or((0, 0));
                let avc = attr(&inf, "CODECS").map_or(true, |c| c.contains("avc1"));
                let uri = format!("/hlsm/{id}?u={}", enc(&abs(base, line)));
                variants.push((api::quality(w, h), avc, inf, uri));
                continue;
            }
            pending = Some(inf);
        }
        if line.starts_with("#EXT-X-STREAM-INF") {
            pending = Some(line.to_string());
        } else if line.starts_with("#EXT-X-I-FRAME-STREAM-INF") {
            // bỏ qua: không cần cho việc phát
        } else if line.starts_with("#EXT-X-MEDIA") {
            header.push(rewrite_uri_attr(line, |u| format!("/hlsm/{id}?u={}", enc(&abs(base, u)))));
        } else if line.starts_with('#') {
            header.push(line.to_string());
        }
    }
    let any_avc = variants.iter().any(|v| v.1);
    let mut keep: Vec<_> = variants.iter().filter(|v| (v.1 || !any_avc) && v.0 <= q).collect();
    if keep.is_empty() {
        if let Some(min) = variants.iter().filter(|v| v.1 || !any_avc).min_by_key(|v| v.0) {
            keep.push(min);
        }
    }
    keep.sort_by_key(|v| std::cmp::Reverse(v.0));
    let mut out = header.join("\n");
    for v in keep {
        out.push('\n');
        out.push_str(&v.2);
        out.push('\n');
        out.push_str(&v.3);
    }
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
    let p = api::player(&core, &id, false).await?;
    let src = p.hls_manifest_url.clone().ok_or_else(|| anyhow!("video không có HLS"))?;
    let resp = fetch(&core, &src, Some(&ua(&core, &p)), None).await?;
    if !resp.status().is_success() {
        return Ok(pass(resp, None, "no-cache"));
    }
    let base = Url::parse(&src).map_err(|e| anyhow!(e))?;
    let text = resp.text().await.map_err(|e| anyhow!(e))?;
    let master = rewrite_master(&text, &base, &id, qq.q.unwrap_or(720));
    Ok(m3u8(attach_subs(&master, &subtitle_media(&id, &p))))
}

async fn hls_media(State(core): S, Path(id): Path<String>, Query(q): Query<UQ>) -> R {
    valid_id(&id)?;
    let u = parse_allowed(&q.u)?;
    let p = api::player(&core, &id, false).await?;
    let resp = fetch(&core, u.as_str(), Some(&ua(&core, &p)), None).await?;
    if !resp.status().is_success() {
        return Ok(pass(resp, None, "no-cache"));
    }
    let text = resp.text().await.map_err(|e| anyhow!(e))?;
    Ok(m3u8(rewrite_media(&text, &u, &id)))
}

async fn hls_seg(State(core): S, Path(id): Path<String>, Query(q): Query<UQ>, h: HeaderMap) -> R {
    valid_id(&id)?;
    let u = parse_allowed(&q.u)?;
    let p = api::player(&core, &id, false).await?;
    let resp = fetch(&core, u.as_str(), Some(&ua(&core, &p)), h.get(header::RANGE)).await?;
    Ok(pass(resp, None, "no-cache"))
}

// ---------- DASH -> HLS ----------

async fn dash_master(State(core): S, Path(id): Path<String>, Query(qq): Query<QQ>) -> R {
    valid_id(&id)?;
    let p = api::player(&core, &id, false).await?;
    let (vids, audio) = dash::pick(&p, qq.q.unwrap_or(720)).ok_or_else(|| anyhow!("không có luồng DASH H.264"))?;
    Ok(m3u8(attach_subs(&dash::master(&id, &vids, audio), &subtitle_media(&id, &p))))
}

/// URL của một luồng theo itag (hình hoặc tiếng).
fn stream_url(p: &VideoPlayer, itag: u32) -> Option<(String, Option<(u64, u64)>, Option<(u64, u64)>)> {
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
    let resp = fetch(core, &with_range(&url, index.0, index.1), Some(&ua(core, &p)), None).await?;
    if !resp.status().is_success() {
        bail!("YouTube trả về {}", resp.status());
    }
    let buf = resp.bytes().await?;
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
        .filter(|(a, b)| b >= a)
        .ok_or_else(|| Err(StatusCode::BAD_REQUEST, "khoảng byte hỏng".into()))?;
    let ctype = "video/mp4";
    for attempt in 0..2 {
        let p = api::player(&core, &id, attempt > 0).await?;
        let (url, _, _) = stream_url(&p, itag).ok_or_else(|| anyhow!("không có itag {itag}"))?;
        let resp = fetch(&core, &with_range(&url, a, b), Some(&ua(&core, &p)), None).await?;
        if resp.status().as_u16() == 403 && attempt == 0 {
            continue; // link hết hạn: lấy lại thông tin luồng rồi thử lần nữa
        }
        return Ok(pass(resp, Some(ctype), "max-age=3600"));
    }
    Ok(StatusCode::BAD_GATEWAY.into_response())
}

// ---------- MP4 liền ----------

async fn raw(State(core): S, Path((id, itag)): Path<(String, u32)>, h: HeaderMap) -> R {
    valid_id(&id)?;
    for attempt in 0..2 {
        let p = api::player(&core, &id, attempt > 0).await?;
        let (url, _, _) = stream_url(&p, itag).ok_or_else(|| anyhow!("không có itag {itag}"))?;
        let resp = fetch(&core, &url, Some(&ua(&core, &p)), h.get(header::RANGE)).await?;
        if resp.status().as_u16() == 403 && attempt == 0 {
            continue;
        }
        let is_audio = p.audio_streams.iter().any(|a| a.itag == itag);
        return Ok(pass(resp, Some(if is_audio { "audio/mp4" } else { "video/mp4" }), "no-cache"));
    }
    Ok(StatusCode::BAD_GATEWAY.into_response())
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
        let i720 = out.find("1280x720").unwrap();
        let i240 = out.find("426x240").unwrap();
        assert!(i720 < i240, "chất lượng cao nhất phải đứng đầu");
        assert!(out.contains("/hlsm/abcdefghijk?u=https%3A%2F%2Fmanifest.googlevideo.com%2Fb%2F720%2Findex.m3u8"));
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
