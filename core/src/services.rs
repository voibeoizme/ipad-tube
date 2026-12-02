//! Dịch vụ bên ngoài: SponsorBlock, DeArrow, Return YouTube Dislike.
//!
//! Cách gọi API dựa theo Stream Tube Desktop (MIT, © 2026 Avaneesh Inamdar):
//! https://github.com/Avaneesh-Inamdar/Stream-Tube-Desktop

use crate::Core;
use anyhow::{bail, Result};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::sync::Arc;
use std::time::Duration;

pub const SB_SERVER: &str = "https://sponsor.ajay.app";

/// Các loại đoạn của SponsorBlock: (mã, tên tiếng Việt, màu).
pub const SB_CATEGORIES: &[(&str, &str, u32)] = &[
    ("sponsor", "Nhà tài trợ", 0x00d400),
    ("selfpromo", "Tự quảng bá", 0xffff00),
    ("interaction", "Kêu gọi tương tác", 0xcc00ff),
    ("intro", "Mở đầu/Chờ", 0x00ffff),
    ("outro", "Kết thúc/Credit", 0x0202ed),
    ("preview", "Xem trước/Tóm tắt", 0x008fd6),
    ("hook", "Câu dẫn/Chào hỏi", 0x395699),
    ("music_offtopic", "Nhạc: đoạn không phải nhạc", 0xff9900),
    ("filler", "Lan man", 0x7300ff),
    ("poi_highlight", "Đoạn nổi bật", 0xff1684),
    ("exclusive_access", "Quyền truy cập riêng", 0x008a5c),
];

fn sha_prefix(id: &str) -> String {
    let h = Sha256::digest(id.as_bytes());
    h.iter().take(2).map(|b| format!("{b:02x}")).collect()
}

async fn get_json(core: &Core, url: &str) -> Result<(u16, Value)> {
    let r = core.http.get(url).timeout(Duration::from_secs(12)).send().await?;
    let status = r.status().as_u16();
    if status == 404 {
        return Ok((404, Value::Null));
    }
    if !r.status().is_success() {
        bail!("HTTP {status}");
    }
    Ok((status, r.json().await?))
}

pub fn categories() -> Value {
    json!(SB_CATEGORIES
        .iter()
        .map(|(id, name, color)| json!({"id": id, "name": name, "color": format!("#{color:06x}")}))
        .collect::<Vec<_>>())
}

/// Các đoạn SponsorBlock của video (đã sắp theo thời gian).
pub async fn sponsor_segments(core: &Arc<Core>, id: &str, cats: &[String]) -> Result<Value> {
    let cats: Vec<&str> = if cats.is_empty() {
        SB_CATEGORIES.iter().map(|c| c.0).collect()
    } else {
        cats.iter().map(|s| s.as_str()).collect()
    };
    let cats_json = serde_json::to_string(&cats)?;
    let url = format!(
        "{SB_SERVER}/api/skipSegments/{}?categories={}&actionTypes={}",
        sha_prefix(id),
        urlencoding::encode(&cats_json),
        urlencoding::encode(r#"["skip","mute","poi","full"]"#)
    );
    let (status, v) = get_json(core, &url).await?;
    if status == 404 {
        return Ok(json!([]));
    }
    let mut out = Vec::new();
    for entry in v.as_array().into_iter().flatten() {
        if entry["videoID"].as_str() != Some(id) {
            continue;
        }
        for seg in entry["segments"].as_array().into_iter().flatten() {
            let (Some(a), Some(b)) = (seg["segment"][0].as_f64(), seg["segment"][1].as_f64()) else { continue };
            let cat = seg["category"].as_str().unwrap_or("").to_string();
            let meta = SB_CATEGORIES.iter().find(|c| c.0 == cat);
            out.push(json!({
                "category": cat,
                "name": meta.map(|m| m.1).unwrap_or("Đoạn"),
                "color": format!("#{:06x}", meta.map(|m| m.2).unwrap_or(0xaaaaaa)),
                "action": seg["actionType"].as_str().unwrap_or("skip"),
                "start": a,
                "end": b,
                "uuid": seg["UUID"],
            }));
        }
    }
    out.sort_by(|a, b| a["start"].as_f64().partial_cmp(&b["start"].as_f64()).unwrap_or(std::cmp::Ordering::Equal));
    Ok(json!(out))
}

/// Báo cho SponsorBlock là một đoạn đã được bỏ qua (giúp thống kê).
pub async fn sponsor_viewed(core: &Arc<Core>, uuid: &str) -> Result<Value> {
    let url = format!("{SB_SERVER}/api/viewedVideoSponsorTime?UUID={}", urlencoding::encode(uuid));
    let _ = core.http.post(&url).timeout(Duration::from_secs(8)).send().await;
    Ok(Value::Null)
}

/// Return YouTube Dislike: lượt thích / không thích.
pub async fn votes(core: &Arc<Core>, id: &str) -> Result<Value> {
    let (_, v) = get_json(core, &format!("https://returnyoutubedislikeapi.com/votes?videoId={id}")).await?;
    let n = |k: &str| v[k].as_u64().unwrap_or(0);
    if n("likes") == 0 && n("dislikes") == 0 && n("viewCount") == 0 {
        return Ok(Value::Null);
    }
    Ok(json!({"likes": n("likes"), "dislikes": n("dislikes"), "views": n("viewCount"), "rating": v["rating"]}))
}

/// DeArrow: tiêu đề và mốc ảnh bìa do cộng đồng sửa lại.
async fn branding_one(core: Arc<Core>, id: String) -> (String, Value) {
    let url = format!("{SB_SERVER}/api/branding/{}", sha_prefix(&id));
    let res = get_json(&core, &url).await.ok().and_then(|(_, v)| {
        let e = v.get(&id)?;
        let title = e["titles"]
            .as_array()
            .and_then(|t| {
                t.iter().find(|x| {
                    !x["original"].as_bool().unwrap_or(false)
                        && (x["locked"].as_bool().unwrap_or(false) || x["votes"].as_i64().unwrap_or(0) >= 0)
                })
            })
            .and_then(|x| x["title"].as_str())
            .map(|t| t.replace('>', "").trim().to_string());
        let thumb = e["thumbnails"]
            .as_array()
            .and_then(|t| t.iter().find(|x| !x["original"].as_bool().unwrap_or(false)))
            .and_then(|x| x["timestamp"].as_f64());
        if title.is_none() && thumb.is_none() {
            return None;
        }
        Some(json!({"title": title, "thumbTime": thumb}))
    });
    (id, res.unwrap_or(Value::Null))
}

pub async fn branding(core: &Arc<Core>, ids: Vec<String>) -> Result<Value> {
    use futures::StreamExt;
    let out: Vec<(String, Value)> = futures::stream::iter(ids.into_iter().take(80).map(|id| branding_one(core.clone(), id)))
        .buffer_unordered(8)
        .collect()
        .await;
    let mut map = serde_json::Map::new();
    for (id, v) in out {
        if !v.is_null() {
            map.insert(id, v);
        }
    }
    Ok(Value::Object(map))
}

pub fn dearrow_thumb_url(id: &str, t: f64) -> String {
    format!("https://dearrow-thumb.ajay.app/api/v1/getThumbnail?videoID={id}&time={t}")
}

#[cfg(test)]
mod tests {
    #[test]
    fn prefix() {
        // sha256("dQw4w9WgXcQ") bắt đầu bằng "5a5c"? kiểm tra độ dài và dạng hex là đủ
        let p = super::sha_prefix("dQw4w9WgXcQ");
        assert_eq!(p.len(), 4);
        assert!(p.chars().all(|c| c.is_ascii_hexdigit()));
    }
}
