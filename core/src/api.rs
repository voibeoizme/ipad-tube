//! Các hàm mà giao diện Swift gọi qua `tube_call(method, args_json)`.

use crate::{dash, Core};
use anyhow::{anyhow, bail, Result};
use futures::StreamExt;
use rustypipe::model::richtext::ToPlaintext;
use rustypipe::model::{ChannelTag, Thumbnail, UrlTarget, VideoCodec, VideoItem, VideoPlayer};
use rustypipe::model::{AudioCodec, VideoFormat};
use rustypipe::model::paginator::Paginator;
use serde_json::{json, Value};
use std::sync::Arc;

pub type Pager = Paginator<VideoItem>;

pub fn friendly_error(e: &anyhow::Error) -> String {
    let s = format!("{e:#}");
    let low = s.to_lowercase();
    if low.contains("dns") || low.contains("connect") || low.contains("timed out") || low.contains("timeout") {
        return format!("Không kết nối được YouTube. Kiểm tra Wi‑Fi rồi thử lại. ({s})");
    }
    if low.contains("unavailable") || low.contains("not available") {
        return format!("Video không xem được (bị gỡ, riêng tư hoặc giới hạn). ({s})");
    }
    if low.contains("age") && low.contains("restrict") {
        return format!("Video giới hạn độ tuổi, cần đăng nhập. ({s})");
    }
    s
}

fn arg_str<'a>(a: &'a Value, k: &str) -> &'a str {
    a[k].as_str().unwrap_or("").trim()
}

pub async fn dispatch(core: &Arc<Core>, method: &str, a: &Value) -> Result<Value> {
    match method {
        "search" => search(core, arg_str(a, "q")).await,
        "more" => more(core, a["pager"].as_u64().unwrap_or(0)).await,
        "channel" => channel(core, arg_str(a, "id")).await,
        "feed" => {
            let ids: Vec<String> = a["ids"]
                .as_array()
                .map(|x| x.iter().filter_map(|v| v.as_str().map(String::from)).collect())
                .unwrap_or_default();
            feed(core, ids).await
        }
        "video" => video(core, arg_str(a, "id")).await,
        "play" => {
            let q = a["q"].as_u64().unwrap_or(720) as u32;
            play(core, arg_str(a, "id"), q, arg_str(a, "mode"), a["refresh"].as_bool().unwrap_or(false)).await
        }
        "drop_pager" => {
            if let Some(id) = a["pager"].as_u64() {
                core.pagers.lock().unwrap().remove(&id);
            }
            Ok(Value::Null)
        }
        "info" => Ok(json!({
            "core": env!("CARGO_PKG_VERSION"),
            "port": core.port,
            "uptime": core.started.elapsed().as_secs(),
        })),
        _ => bail!("Không có hàm '{method}'"),
    }
}

// ---------- Chuyển dữ liệu sang JSON cho giao diện ----------

fn best_thumb(t: &[Thumbnail], max_w: u32) -> Option<String> {
    t.iter()
        .filter(|x| x.width <= max_w || x.width == 0)
        .max_by_key(|x| x.width)
        .or_else(|| t.iter().min_by_key(|x| x.width))
        .map(|x| if x.url.starts_with("//") { format!("https:{}", x.url) } else { x.url.clone() })
}

fn channel_json(c: &ChannelTag) -> Value {
    json!({
        "channel": c.name,
        "channelId": c.id,
        "avatar": best_thumb(&c.avatar, 176),
        "subscribers": c.subscriber_count,
    })
}

pub fn video_json(v: &VideoItem) -> Value {
    let mut o = json!({
        "id": v.id,
        "title": v.name,
        "duration": v.duration,
        "views": v.view_count,
        "date": v.publish_date.map(|d| d.unix_timestamp()),
        "dateText": v.publish_date_txt,
        "live": v.is_live,
        "short": v.is_short,
        "upcoming": v.is_upcoming,
    });
    if let Some(c) = &v.channel {
        let cj = channel_json(c);
        for k in ["channel", "channelId", "avatar"] {
            o[k] = cj[k].clone();
        }
    }
    o
}

fn items_json(items: &[VideoItem]) -> Vec<Value> {
    items.iter().filter(|v| !v.is_upcoming).map(video_json).collect()
}

fn store_pager(core: &Core, p: Pager) -> Option<u64> {
    if p.is_exhausted() {
        return None;
    }
    let id = core.new_id();
    let mut map = core.pagers.lock().unwrap();
    if map.len() > 40 {
        // giữ bộ nhớ gọn: bỏ các danh sách cũ nhất
        let mut keys: Vec<u64> = map.keys().copied().collect();
        keys.sort_unstable();
        for k in keys.iter().take(map.len() - 30) {
            map.remove(k);
        }
    }
    map.insert(id, p);
    Some(id)
}

// ---------- Tìm kiếm, kênh, bảng tin ----------

fn looks_like_link(q: &str) -> bool {
    let l = q.to_lowercase();
    l.contains("youtu.be/") || l.contains("youtube.com/") || (l.starts_with('@') && !l.contains(' '))
}

async fn search(core: &Arc<Core>, q: &str) -> Result<Value> {
    if q.is_empty() {
        bail!("Hãy nhập từ khoá");
    }
    if looks_like_link(q) {
        match core.rp.query().resolve_string(q, false).await {
            Ok(UrlTarget::Video { id, start_time }) => {
                return Ok(json!({"target": {"type": "video", "id": id, "t": start_time}}))
            }
            Ok(UrlTarget::Channel { id }) => return Ok(json!({"target": {"type": "channel", "id": id}})),
            _ => {}
        }
    }
    let r = core.rp.query().search::<VideoItem, _>(q).await?;
    let items = items_json(&r.items.items);
    Ok(json!({
        "items": items,
        "pager": store_pager(core, r.items),
        "corrected": r.corrected_query,
    }))
}

async fn more(core: &Arc<Core>, id: u64) -> Result<Value> {
    let p = core.pagers.lock().unwrap().get(&id).cloned();
    let Some(p) = p else { return Ok(json!({"items": [], "pager": null})) };
    let next = p.next(core.rp.query()).await?;
    let mut map = core.pagers.lock().unwrap();
    match next {
        Some(n) => {
            let items = items_json(&n.items);
            let done = n.is_exhausted() || n.items.is_empty();
            if done {
                map.remove(&id);
            } else {
                map.insert(id, n);
            }
            Ok(json!({"items": items, "pager": if done { None } else { Some(id) }}))
        }
        None => {
            map.remove(&id);
            Ok(json!({"items": [], "pager": null}))
        }
    }
}

fn is_channel_id(s: &str) -> bool {
    s.len() == 24 && s.starts_with("UC")
}

async fn resolve_channel(core: &Arc<Core>, id: &str) -> Result<String> {
    if is_channel_id(id) {
        return Ok(id.to_string());
    }
    match core.rp.query().resolve_string(id, false).await? {
        UrlTarget::Channel { id } => Ok(id),
        _ => bail!("Không phải đường dẫn kênh"),
    }
}

async fn channel(core: &Arc<Core>, id: &str) -> Result<Value> {
    let id = resolve_channel(core, id).await?;
    let c = core.rp.query().channel_videos(&id).await?;
    let mut items = items_json(&c.content.items);
    for it in items.iter_mut() {
        if it["channel"].is_null() {
            it["channel"] = json!(c.name);
            it["channelId"] = json!(c.id);
        }
    }
    Ok(json!({
        "id": c.id,
        "name": c.name,
        "handle": c.handle,
        "subscribers": c.subscriber_count,
        "videoCount": c.video_count,
        "avatar": best_thumb(&c.avatar, 176),
        "description": c.description,
        "items": items,
        "pager": store_pager(core, c.content),
    }))
}

async fn channel_latest(core: Arc<Core>, id: String) -> std::result::Result<Vec<Value>, String> {
    // RSS nhanh và có ngày đăng; nếu lỗi thì đọc trang "Video" của kênh.
    match core.rp.query().channel_rss(&id).await {
        Ok(rss) => Ok(rss
            .videos
            .iter()
            .map(|v| {
                json!({
                    "id": v.id,
                    "title": v.name,
                    "views": v.view_count,
                    "date": v.publish_date.unix_timestamp(),
                    "channel": rss.name,
                    "channelId": rss.id,
                })
            })
            .collect()),
        Err(_) => match core.rp.query().channel_videos(&id).await {
            Ok(c) => Ok(c
                .content
                .items
                .iter()
                .take(15)
                .map(|v| {
                    let mut o = video_json(v);
                    o["channel"] = json!(c.name);
                    o["channelId"] = json!(c.id);
                    o
                })
                .collect()),
            Err(e) => Err(format!("{id}: {e}")),
        },
    }
}

async fn feed(core: &Arc<Core>, ids: Vec<String>) -> Result<Value> {
    let results: Vec<_> = futures::stream::iter(ids.into_iter().map(|id| channel_latest(core.clone(), id)))
        .buffer_unordered(6)
        .collect()
        .await;
    let mut items = Vec::new();
    let mut failed = Vec::new();
    for r in results {
        match r {
            Ok(v) => items.extend(v),
            Err(e) => failed.push(e),
        }
    }
    items.sort_by_key(|v| std::cmp::Reverse(v["date"].as_i64().unwrap_or(0)));
    items.truncate(150);
    Ok(json!({"items": items, "failed": failed}))
}

// ---------- Video ----------

async fn video(core: &Arc<Core>, id: &str) -> Result<Value> {
    if id.len() != 11 {
        bail!("Mã video không hợp lệ");
    }
    match core.rp.query().video_details(id).await {
        Ok(d) => {
            let mut o = json!({
                "id": d.id,
                "title": d.name,
                "description": d.description.to_plaintext(),
                "views": d.view_count,
                "likes": d.like_count,
                "date": d.publish_date.map(|x| x.unix_timestamp()),
                "dateText": d.publish_date_txt,
                "live": d.is_live,
                "chapters": d.chapters.iter().map(|c| json!({"title": c.name, "t": c.position})).collect::<Vec<_>>(),
                "related": items_json(&d.recommended.items),
            });
            let cj = channel_json(&d.channel);
            for (k, v) in cj.as_object().unwrap() {
                o[k] = v.clone();
            }
            o["relatedPager"] = json!(store_pager(core, d.recommended));
            Ok(o)
        }
        Err(e) => {
            // Dự phòng: lấy thông tin cơ bản từ player.
            let p = player(core, id, false).await.map_err(|_| anyhow!(e))?;
            let d = &p.details;
            Ok(json!({
                "id": d.id,
                "title": d.name,
                "description": d.description,
                "views": d.view_count,
                "duration": d.duration,
                "channel": d.channel_name,
                "channelId": d.channel_id,
                "live": d.is_live,
                "related": [],
            }))
        }
    }
}

/// Lấy (và giữ tạm) thông tin luồng phát của video.
pub async fn player(core: &Arc<Core>, id: &str, refresh: bool) -> Result<Arc<VideoPlayer>> {
    let now = time::OffsetDateTime::now_utc();
    if !refresh {
        if let Some(p) = core.players.lock().await.get(id) {
            if p.valid_until > now + time::Duration::minutes(10) {
                return Ok(p.clone());
            }
        }
    }
    let p = Arc::new(core.rp.query().player(id).await?);
    let mut map = core.players.lock().await;
    map.retain(|_, v| v.valid_until > now);
    map.insert(id.to_string(), p.clone());
    Ok(p)
}

/// Độ phân giải tính theo cạnh ngắn (video dọc 720x1280 vẫn tính là 720p).
pub fn quality(w: u32, h: u32) -> u32 {
    if w > 0 && h > 0 {
        w.min(h)
    } else {
        h
    }
}

fn progressive(p: &VideoPlayer, q: u32) -> Option<u32> {
    p.video_streams
        .iter()
        .filter(|s| s.codec == VideoCodec::Avc1 && s.format == VideoFormat::Mp4 && quality(s.width, s.height) <= q)
        .max_by_key(|s| (quality(s.width, s.height), s.bitrate))
        .map(|s| s.itag)
}

async fn play(core: &Arc<Core>, id: &str, q: u32, mode: &str, refresh: bool) -> Result<Value> {
    if id.len() != 11 {
        bail!("Mã video không hợp lệ");
    }
    let p = player(core, id, refresh).await?;
    if p.drm.is_some() {
        bail!("Video có DRM (phim, nội dung trả phí), app không phát được");
    }
    let mut qualities: Vec<u32> = p
        .video_only_streams
        .iter()
        .chain(p.video_streams.iter())
        .filter(|s| s.codec == VideoCodec::Avc1)
        .map(|s| quality(s.width, s.height))
        .filter(|x| *x >= 144)
        .collect();
    qualities.sort_unstable();
    qualities.dedup();

    let mut src: Vec<(&str, Value)> = Vec::new();
    if let Some(_) = &p.hls_manifest_url {
        src.push(("hls", json!({"kind": "hls", "url": core.local(&format!("/hls/{id}/master.m3u8?q={q}"))})));
    }
    if dash::pick(&p, q).is_some() {
        src.push(("dash", json!({"kind": "dash", "url": core.local(&format!("/dash/{id}/master.m3u8?q={q}"))})));
    }
    if let Some(itag) = progressive(&p, q) {
        src.push(("mp4", json!({"kind": "mp4", "url": core.local(&format!("/raw/{id}/{itag}"))})));
    }
    if let Some(h) = &p.hls_manifest_url {
        src.push(("direct", json!({"kind": "direct", "url": h})));
    }
    let order: &[&str] = match mode {
        "dash" => &["dash", "hls", "mp4", "direct"],
        "mp4" => &["mp4", "dash", "hls", "direct"],
        "direct" => &["direct", "hls", "dash", "mp4"],
        _ => &["hls", "dash", "mp4", "direct"],
    };
    let mut sources = Vec::new();
    for k in order {
        if let Some((_, v)) = src.iter().find(|(kk, _)| kk == k) {
            sources.push(v.clone());
        }
    }
    if sources.is_empty() {
        bail!("Không tìm thấy luồng H.264 mà iPad phát được cho video này");
    }
    let has_aac = p.audio_streams.iter().any(|a| a.codec == AudioCodec::Mp4a);
    Ok(json!({
        "sources": sources,
        "qualities": qualities,
        "duration": p.details.duration,
        "live": p.details.is_live,
        "client": format!("{:?}", p.client_type),
        "aac": has_aac,
    }))
}
