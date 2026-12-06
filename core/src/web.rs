//! Đọc thẳng các trang web của YouTube (client WEB) cho những chỗ rustypipe hoặc
//! giao diện TV đọc sai / thiếu: video đề xuất, số người đăng ký, ảnh kênh, kênh
//! đã đăng video. Ảnh kênh và kênh đăng video được nhớ vào đĩa để lần mở app sau
//! không phải hỏi lại.

use crate::account::{best_thumb, find};
use crate::Core;
use anyhow::{anyhow, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::Duration;

const WEB_VERSION: &str = "2.20251120.01.00";

pub(crate) async fn call(core: &Core, endpoint: &str, mut body: Value) -> Result<Value> {
    body["context"] = json!({ "client": { "clientName": "WEB", "clientVersion": WEB_VERSION, "hl": "vi", "gl": "VN" } });
    let rb = core
        .http
        .post(format!("https://www.youtube.com/youtubei/v1/{endpoint}?prettyPrint=false"))
        .header("X-YouTube-Client-Name", "1")
        .header("X-YouTube-Client-Version", WEB_VERSION)
        .header("Origin", "https://www.youtube.com")
        .header("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36")
        .timeout(std::time::Duration::from_secs(15))
        .json(&body);
    let r = crate::send_retry(rb).await?;
    let status = r.status();
    if !status.is_success() {
        anyhow::bail!("YouTube (web/{endpoint}) trả về {status}");
    }
    Ok(r.json().await?)
}

// ---------- Bộ nhớ ảnh kênh / kênh đăng video (lưu đĩa) ----------

#[derive(Default, Serialize, Deserialize)]
struct Store {
    /// mã kênh (UC… / @handle) -> ảnh ("" = kênh không có ảnh)
    avatars: HashMap<String, String>,
    /// mã video -> (tên kênh, @handle)
    owners: HashMap<String, (String, String)>,
}

struct Cache {
    store: Store,
    loaded: bool,
    dirty: bool,
}

static CACHE: std::sync::LazyLock<Mutex<Cache>> =
    std::sync::LazyLock::new(|| Mutex::new(Cache { store: Store::default(), loaded: false, dirty: false }));

/// Ảnh kênh đang được hỏi: các yêu cầu cùng kênh chờ chung một lần hỏi.
static INFLIGHT: Mutex<Option<HashMap<String, Arc<tokio::sync::Mutex<()>>>>> = Mutex::new(None);

fn cache_file(core: &Core) -> std::path::PathBuf {
    std::path::Path::new(&core.storage_dir).join("web_cache.json")
}

fn with_cache<T>(core: &Core, f: impl FnOnce(&mut Store) -> T) -> T {
    let mut c = CACHE.lock().unwrap();
    if !c.loaded {
        c.loaded = true;
        if let Ok(b) = std::fs::read(cache_file(core)) {
            if let Ok(s) = serde_json::from_slice::<Store>(&b) {
                c.store = s;
            }
        }
    }
    f(&mut c.store)
}

/// Ghi xuống đĩa, gộp các thay đổi trong 20 giây thành một lần ghi.
fn mark_dirty(core: &Core) {
    {
        let mut c = CACHE.lock().unwrap();
        if c.dirty {
            return; // đã hẹn ghi
        }
        c.dirty = true;
    }
    let path = cache_file(core);
    tokio::spawn(async move {
        tokio::time::sleep(Duration::from_secs(20)).await;
        let data = {
            let mut c = CACHE.lock().unwrap();
            c.dirty = false;
            if c.store.avatars.len() > 4000 {
                c.store.avatars.clear();
            }
            if c.store.owners.len() > 6000 {
                c.store.owners.clear();
            }
            serde_json::to_vec(&c.store).ok()
        };
        if let Some(d) = data {
            let _ = tokio::task::spawn_blocking(move || {
                let tmp = path.with_extension("tmp");
                if std::fs::write(&tmp, d).is_ok() {
                    let _ = std::fs::rename(tmp, path);
                }
            })
            .await;
        }
    });
}

/// Ảnh kênh đã biết (không gọi mạng).
pub fn cached_avatar(core: &Core, id: &str) -> Option<String> {
    with_cache(core, |s| s.avatars.get(id).filter(|a| !a.is_empty()).cloned())
}

/// Ảnh đại diện của kênh (mã UC… hoặc @handle). Giao diện TV không gửi ảnh kênh.
pub async fn channel_avatar(core: &Core, id: &str) -> Result<Option<String>> {
    if let Some(a) = with_cache(core, |s| s.avatars.get(id).cloned()) {
        return Ok(Some(a).filter(|a| !a.is_empty()));
    }
    let lock = INFLIGHT.lock().unwrap().get_or_insert_with(Default::default).entry(id.to_string()).or_default().clone();
    let _g = lock.lock().await;
    // một yêu cầu khác vừa hỏi xong
    if let Some(a) = with_cache(core, |s| s.avatars.get(id).cloned()) {
        return Ok(Some(a).filter(|a| !a.is_empty()));
    }
    let res = lookup_avatar(core, id).await;
    if let Some(m) = INFLIGHT.lock().unwrap().as_mut() {
        m.remove(id);
    }
    let url = res?;
    with_cache(core, |s| s.avatars.insert(id.to_string(), url.clone().unwrap_or_default()));
    mark_dirty(core);
    Ok(url)
}

async fn lookup_avatar(core: &Core, id: &str) -> Result<Option<String>> {
    let browse_id = if id.starts_with("UC") {
        id.to_string()
    } else {
        let r = call(core, "navigation/resolve_url", json!({ "url": format!("https://www.youtube.com/{id}") })).await?;
        find(&r, "browseEndpoint")
            .and_then(|b| b.get("browseId"))
            .and_then(Value::as_str)
            .ok_or_else(|| anyhow!("không tìm thấy kênh {id}"))?
            .to_string()
    };
    let r = call(core, "browse", json!({ "browseId": browse_id })).await?;
    Ok(extract_avatar(&r))
}

fn extract_avatar(r: &Value) -> Option<String> {
    r.pointer("/metadata/channelMetadataRenderer/avatar")
        .and_then(best_thumb)
        .or_else(|| {
            find(r, "pageHeaderViewModel")
                .and_then(|h| find(h, "avatarViewModel"))
                .and_then(|a| a.get("image"))
                .and_then(best_thumb)
        })
        .map(|u| if u.starts_with("//") { format!("https:{u}") } else { u })
        .map(|u| small_avatar(&u))
}

/// Kênh thật sự đã đăng video (giao diện TV đôi khi ghi tên nghệ sĩ của bài hát).
/// Hỏi oEmbed (nhẹ, không cần đăng nhập); sửa tên kênh, mã kênh, điền ảnh đã biết.
pub async fn fix_owners(core: &Core, items: &mut [Value]) {
    let ids: Vec<String> = with_cache(core, |s| {
        items
            .iter()
            .filter(|v| v["type"] == "video")
            .filter_map(|v| v["id"].as_str())
            .filter(|id| !s.owners.contains_key(*id))
            .map(str::to_string)
            .collect()
    });
    if !ids.is_empty() {
        let jobs = ids.into_iter().map(|id| async move {
            let rb = core
                .http
                .get("https://www.youtube.com/oembed")
                .query(&[("url", format!("https://www.youtube.com/watch?v={id}")), ("format", "json".into())])
                .timeout(Duration::from_secs(5));
            let r: Value = crate::send_retry(rb)
                .await
                .ok()?
                .json()
                .await
                .ok()?;
            let name = r.get("author_name")?.as_str()?.to_string();
            let url = r.get("author_url").and_then(Value::as_str).unwrap_or("");
            let handle = url.rsplit('/').next().filter(|h| h.starts_with('@') || h.starts_with("UC")).unwrap_or("").to_string();
            Some((id, name, handle))
        });
        let got: Vec<_> = futures::future::join_all(jobs).await.into_iter().flatten().collect();
        if !got.is_empty() {
            with_cache(core, |s| {
                for (id, name, handle) in got {
                    s.owners.insert(id, (name, handle));
                }
            });
            mark_dirty(core);
        }
    }
    with_cache(core, |s| {
        for v in items.iter_mut() {
            if let Some((name, handle)) = v["id"].as_str().and_then(|id| s.owners.get(id)) {
                let differs = v["channel"].as_str() != Some(name.as_str());
                if differs {
                    v["channel"] = json!(name);
                }
                if !handle.is_empty() && (differs || !v["channelId"].is_string()) {
                    v["channelId"] = json!(handle);
                }
            }
            if !v["avatar"].is_string() {
                if let Some(a) = v["channelId"].as_str().and_then(|c| s.avatars.get(c)).filter(|a| !a.is_empty()) {
                    v["avatar"] = json!(a);
                }
            }
        }
    });
}

// ---------- Thẻ cuối video, âm lượng (IOS player, dự phòng WEB) ----------

async fn ios_player(core: &Core, id: &str) -> Result<Value> {
    let body = json!({
        "videoId": id,
        "contentCheckOk": true,
        "racyCheckOk": true,
        "context": {
            "client": {
                "clientName": "IOS",
                "clientVersion": crate::hlsclient::IOS_VERSION,
                "deviceMake": "Apple",
                "deviceModel": "iPhone16,2",
                "osName": "iPhone",
                "osVersion": "18.3.2.22D82",
                "hl": "vi",
                "gl": "VN"
            }
        }
    });
    let rb = core
        .http
        .post("https://www.youtube.com/youtubei/v1/player?prettyPrint=false")
        .header("User-Agent", crate::hlsclient::IOS_UA)
        .header("X-YouTube-Client-Name", "5")
        .header("X-YouTube-Client-Version", crate::hlsclient::IOS_VERSION)
        .header("Origin", "https://www.youtube.com")
        .timeout(Duration::from_secs(15))
        .json(&body);
    let r = crate::send_retry(rb).await?;
    let status = r.status();
    if !status.is_success() {
        anyhow::bail!("YouTube (ios/player) trả về {status}");
    }
    let v: Value = r.json().await?;
    let st = v.pointer("/playabilityStatus/status").and_then(Value::as_str).unwrap_or("");
    if !st.is_empty() && st != "OK" {
        let reason = v.pointer("/playabilityStatus/reason").and_then(Value::as_str).unwrap_or(st);
        anyhow::bail!("YouTube (ios/player): {reason}");
    }
    Ok(v)
}

fn parse_loudness(r: &Value) -> Option<f64> {
    if let Some(db) = r.pointer("/playerConfig/audioConfig/loudnessDb").and_then(Value::as_f64).filter(|v| v.is_finite()) {
        return Some(db);
    }
    if let Some(db) = r
        .pointer("/streamingData/adaptiveFormats")
        .and_then(Value::as_array)
        .and_then(|arr| arr.iter().filter_map(|f| f.get("loudnessDb").and_then(Value::as_f64)).find(|v| v.is_finite()))
    {
        return Some(db);
    }
    let ac = r.pointer("/playerConfig/audioConfig")?;
    let abs = ac
        .get("trackAbsoluteLoudnessLkfs")
        .and_then(Value::as_f64)
        .or_else(|| ac.get("perceptualLoudnessDb").and_then(Value::as_f64))
        .filter(|v| v.is_finite())?;
    let target = ac.get("loudnessTargetLkfs").and_then(Value::as_f64).filter(|v| v.is_finite()).unwrap_or(-14.0);
    Some(abs - target)
}

/// {"loudnessDb": số?, "endscreen": [...]}: như Stream Tube 1.0.5 (streams.rs:
/// parse_endscreen, loudness_db). Dùng client IOS (client WEB trả UNPLAYABLE khi thiếu chữ ký).
pub async fn player_extras(core: &Core, id: &str) -> Result<Value> {
    let r = match ios_player(core, id).await {
        Ok(v) => v,
        Err(e) => {
            crate::tlog!("[web] player_extras ios lỗi ({e:#}), thử web");
            call(core, "player", json!({ "videoId": id, "contentCheckOk": true, "racyCheckOk": true })).await?
        }
    };
    Ok(json!({
        "loudnessDb": parse_loudness(&r),
        "endscreen": parse_endscreen(&r),
    }))
}

fn ms(v: Option<&Value>) -> f64 {
    v.and_then(|v| v.as_str().and_then(|x| x.parse::<f64>().ok()).or_else(|| v.as_f64())).unwrap_or(0.0)
}

fn parse_endscreen(r: &Value) -> Vec<Value> {
    let Some(elements) = r.pointer("/endscreen/endscreenRenderer/elements").and_then(Value::as_array) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for item in elements {
        let Some(el) = item.get("endscreenElementRenderer") else { continue };
        let f = |k: &str| el.get(k).and_then(Value::as_f64).unwrap_or(0.0);
        let (start, end) = (ms(el.get("startMs")), ms(el.get("endMs")));
        let width = f("width");
        if width <= 0.0 || end <= start {
            continue;
        }
        let style = el.get("style").and_then(Value::as_str).unwrap_or("");
        let ep = el.get("endpoint");
        let s = |p: &str| ep.and_then(|e| e.pointer(p)).and_then(Value::as_str);
        let (kind, target) = if style == "PLAYLIST" {
            if let Some(p) = s("/watchEndpoint/playlistId").or_else(|| s("/watchPlaylistEndpoint/playlistId")) {
                ("playlist", p)
            } else if let Some(b) = s("/browseEndpoint/browseId") {
                match b.strip_prefix("VL") {
                    Some(p) => ("playlist", p),
                    None => ("channel", b),
                }
            } else if let Some(v) = s("/watchEndpoint/videoId") {
                ("video", v)
            } else {
                continue;
            }
        } else if let Some(v) = s("/watchEndpoint/videoId") {
            ("video", v)
        } else if let Some(p) = s("/watchPlaylistEndpoint/playlistId") {
            ("playlist", p)
        } else if let Some(b) = s("/browseEndpoint/browseId") {
            match b.strip_prefix("VL") {
                Some(p) => ("playlist", p),
                None => ("channel", b),
            }
        } else {
            continue;
        };
        let image = el
            .pointer("/image/thumbnails")
            .and_then(Value::as_array)
            .and_then(|t| t.last())
            .and_then(|t| t.get("url"))
            .and_then(Value::as_str)
            .map(|u| if u.starts_with("//") { format!("https:{u}") } else { u.to_string() });
        out.push(json!({
            "style": style,
            "title": el.get("title").map(crate::account::text).unwrap_or_default(),
            "image": image,
            "left": f("left"), "top": f("top"), "width": width,
            "aspect": el.get("aspectRatio").and_then(Value::as_f64).unwrap_or(16.0 / 9.0).max(0.25),
            "start": start / 1000.0, "end": end / 1000.0,
            "kind": kind, "target": target,
        }));
    }
    out
}

// ---------- Trang xem, trang kênh ----------

/// Video đề xuất từ trang xem (WEB `next`), đọc thẳng `lockupViewModel` để có đủ
/// kênh, lượt xem, thời gian đăng, thời lượng (rustypipe bỏ mất kênh khi tên kênh
/// không kèm link, và không đọc được kiểu lượt xem mới "12 N").
pub async fn related(core: &Core, id: &str) -> Result<Vec<Value>> {
    Ok(watch(core, id).await?.related)
}

/// Những gì trang xem (WEB `next`) cho biết: video đề xuất và kênh đăng video.
pub struct Watch {
    pub related: Vec<Value>,
    /// {"channel","channelId","avatar","subscribers"} (trường nào thiếu thì bỏ)
    pub owner: Value,
}

pub async fn watch(core: &Core, id: &str) -> Result<Watch> {
    let r = call(core, "next", json!({ "videoId": id })).await?;
    let owner = parse_owner(&r);
    if let (Some(c), Some(a)) = (owner["channelId"].as_str(), owner["avatar"].as_str()) {
        with_cache(core, |s| s.avatars.insert(c.to_string(), a.to_string()));
        mark_dirty(core);
    }
    Ok(Watch { related: parse_related(&r), owner })
}

fn parse_owner(r: &Value) -> Value {
    let mut o = json!({});
    let Some(v) = find(r, "videoOwnerRenderer") else { return o };
    if let Some(t) = v.get("title") {
        let name = crate::account::text(t);
        if !name.is_empty() {
            o["channel"] = json!(name);
        }
        if let Some(b) = t.pointer("/runs/0/navigationEndpoint/browseEndpoint/browseId").and_then(Value::as_str) {
            o["channelId"] = json!(b);
        }
    }
    if let Some(a) = v.get("thumbnail").and_then(best_thumb) {
        let a = if a.starts_with("//") { format!("https:{a}") } else { a };
        o["avatar"] = json!(small_avatar(&a));
    }
    if let Some(n) = v.get("subscriberCountText").map(crate::account::text).as_deref().and_then(parse_vi_count) {
        o["subscribers"] = json!(n);
    }
    o
}

fn parse_related(r: &Value) -> Vec<Value> {
    let mut list = Vec::new();
    crate::account::find_all(r, "lockupViewModel", &mut list);
    list.into_iter().filter_map(|l| parse_lockup_video(l, None, None, None)).collect()
}

fn parse_lockup_video(
    l: &Value,
    def_channel: Option<&str>,
    def_channel_id: Option<&str>,
    def_avatar: Option<&str>,
) -> Option<Value> {
    if l.get("contentType").and_then(Value::as_str) != Some("LOCKUP_CONTENT_TYPE_VIDEO") {
        return None;
    }
    let vid = l.get("contentId").and_then(Value::as_str)?;
    let md = l.pointer("/metadata/lockupMetadataViewModel");
    let title = md.and_then(|m| m.pointer("/title/content")).and_then(Value::as_str).unwrap_or_default();
    let rows: Vec<Vec<String>> = md
        .and_then(|m| m.pointer("/metadata/contentMetadataViewModel/metadataRows"))
        .and_then(Value::as_array)
        .map(|rows| {
            rows.iter()
                .map(|row| {
                    row.get("metadataParts")
                        .and_then(Value::as_array)
                        .map(|ps| {
                            ps.iter()
                                .filter_map(|p| p.pointer("/text/content").and_then(Value::as_str))
                                .map(|s| s.trim().to_string())
                                .filter(|s| !s.is_empty())
                                .collect()
                        })
                        .unwrap_or_default()
                })
                .collect()
        })
        .unwrap_or_default();
    // Trang xem có 2 dòng: [tên kênh], [lượt xem, thời gian].
    // Tab Video/Trực tiếp của kênh chỉ có 1 dòng: [lượt xem, thời gian].
    let (channel, views, date) = if rows.len() >= 2 {
        (Some(rows[0].join(" và ")), rows[1].first().cloned(), rows[1].get(1).cloned())
    } else if let Some(r) = rows.first() {
        let (v, d) = if r.len() >= 2 {
            (Some(r[0].clone()), Some(r[1].clone()))
        } else if let Some(only) = r.first() {
            let low = only.to_lowercase();
            if low.contains("xem") || low.contains("view") {
                (Some(only.clone()), None)
            } else {
                (None, Some(only.clone()))
            }
        } else {
            (None, None)
        };
        (None, v, d)
    } else {
        (None, None, None)
    };
    let channel = channel.filter(|s| !s.is_empty()).or_else(|| def_channel.filter(|s| !s.is_empty()).map(str::to_string));
    let mut badges = Vec::new();
    if let Some(img) = l.get("contentImage") {
        crate::account::find_all(img, "thumbnailBadgeViewModel", &mut badges);
    }
    let badge = badges.iter().filter_map(|b| b.get("text").and_then(Value::as_str)).next().unwrap_or("");
    let duration = parse_clock(badge);
    let badge_low = badge.to_lowercase();
    let views_low = views.as_deref().unwrap_or("").to_lowercase();
    let live = badge_low.contains("trực tiếp")
        || badge_low.contains("live")
        || views_low.contains("đang xem")
        || views_low.contains("watching");
    let avatar = md
        .and_then(|m| find(m, "avatarViewModel"))
        .and_then(|a| a.pointer("/image/sources/0/url"))
        .and_then(Value::as_str)
        .or(def_avatar);
    let channel_id = md
        .and_then(|m| find(m, "browseEndpoint"))
        .and_then(|b| b.get("browseId"))
        .and_then(Value::as_str)
        .filter(|b| b.starts_with("UC"))
        .or(def_channel_id);
    // "12 N lượt xem" hoặc "12 N": giữ chữ, thêm "lượt xem" nếu thiếu
    let views = views.map(|v| {
        let l = v.to_lowercase();
        if l.contains("xem") || l.contains("view") { v } else { format!("{v} lượt xem") }
    });
    Some(json!({
        "type": "video", "id": vid, "title": title, "channel": channel, "channelId": channel_id,
        "viewsText": views, "dateText": date, "duration": duration, "live": live, "avatar": avatar,
        "members": crate::account::is_members_only(l),
    }))
}

fn parse_legacy_channel_video(
    v: &Value,
    def_channel: &str,
    def_channel_id: &str,
    def_avatar: Option<&str>,
) -> Option<Value> {
    let vid = v.get("videoId").and_then(Value::as_str)?;
    let title = v.get("title").map(crate::account::text).unwrap_or_default();
    let dur = v
        .get("lengthText")
        .map(crate::account::text)
        .or_else(|| {
            let mut ov = Vec::new();
            crate::account::find_all(v, "thumbnailOverlayTimeStatusRenderer", &mut ov);
            ov.first().and_then(|o| o.get("text")).map(crate::account::text)
        })
        .unwrap_or_default();
    let duration = parse_clock(&dur);
    let views = v
        .get("shortViewCountText")
        .or_else(|| v.get("viewCountText"))
        .map(crate::account::text)
        .filter(|s| !s.is_empty());
    let date = v.get("publishedTimeText").map(crate::account::text).filter(|s| !s.is_empty());
    let dur_low = dur.to_lowercase();
    let views_low = views.as_deref().unwrap_or("").to_lowercase();
    let live = dur_low.contains("trực tiếp")
        || dur_low.contains("live")
        || views_low.contains("đang xem")
        || views_low.contains("watching");
    Some(json!({
        "type": "video",
        "id": vid,
        "title": title,
        "channel": (!def_channel.is_empty()).then_some(def_channel),
        "channelId": (!def_channel_id.is_empty()).then_some(def_channel_id),
        "viewsText": views,
        "dateText": date,
        "duration": duration,
        "live": live,
        "avatar": def_avatar,
        "members": crate::account::is_members_only(v),
    }))
}

pub fn parse_channel_page(
    r: &Value,
    def_channel: &str,
    def_channel_id: &str,
    def_avatar: Option<&str>,
) -> (Vec<Value>, Option<String>) {
    let ch = (!def_channel.is_empty()).then_some(def_channel);
    let cid = (!def_channel_id.is_empty()).then_some(def_channel_id);
    let mut lockups = Vec::new();
    crate::account::find_all(r, "lockupViewModel", &mut lockups);
    let mut seen = std::collections::HashSet::new();
    let mut items: Vec<Value> = lockups
        .into_iter()
        .filter_map(|l| parse_lockup_video(l, ch, cid, def_avatar))
        .filter(|v| seen.insert(v["id"].as_str().unwrap_or("").to_string()))
        .collect();
    if items.is_empty() {
        for key in ["videoRenderer", "gridVideoRenderer"] {
            let mut list = Vec::new();
            crate::account::find_all(r, key, &mut list);
            for v in list {
                if let Some(it) = parse_legacy_channel_video(v, def_channel, def_channel_id, def_avatar) {
                    if seen.insert(it["id"].as_str().unwrap_or("").to_string()) {
                        items.push(it);
                    }
                }
            }
        }
    }
    let mut conts = Vec::new();
    crate::account::find_all(r, "continuationItemRenderer", &mut conts);
    let next = conts.into_iter().find_map(|c| {
        find(c, "continuationCommand")
            .and_then(|cmd| cmd.get("token"))
            .and_then(Value::as_str)
            .filter(|t| !t.is_empty())
            .map(str::to_string)
    });
    (items, next)
}

/// Đọc tab Video hoặc Trực tiếp của kênh thẳng từ WEB `browse` để giữ nguyên
/// thời gian đăng ("10 ngày trước") và lượt xem ("22 N lượt xem") trong `lockupViewModel`.
pub async fn channel_tab(core: &Core, id: &str, tab: &str) -> Result<(Value, Option<String>)> {
    let params = if tab == "live" { "EgdzdHJlYW1z8gYECgJ6AA==" } else { "EgZ2aWRlb3PyBgQKAjoA" };
    let r = call(core, "browse", json!({ "browseId": id, "params": params })).await?;
    let name = r
        .pointer("/metadata/channelMetadataRenderer/title")
        .and_then(Value::as_str)
        .or_else(|| find(&r, "pageHeaderViewModel").and_then(|h| h.pointer("/title/dynamicTextViewModel/text/content")).and_then(Value::as_str))
        .unwrap_or_default()
        .to_string();
    let handle = r
        .pointer("/metadata/channelMetadataRenderer/vanityChannelUrl")
        .and_then(Value::as_str)
        .and_then(|u| u.rsplit('/').next())
        .filter(|s| s.starts_with('@'))
        .map(str::to_string);
    let description = r.pointer("/metadata/channelMetadataRenderer/description").and_then(Value::as_str).map(str::to_string);
    let avatar = extract_avatar(&r);
    if let Some(ref a) = avatar {
        with_cache(core, |s| s.avatars.insert(id.to_string(), a.clone()));
        mark_dirty(core);
    }
    let banner = find(&r, "pageHeaderViewModel")
        .and_then(|h| h.pointer("/banner/imageBannerViewModel/image"))
        .and_then(best_thumb)
        .map(|u| if u.starts_with("//") { format!("https:{u}") } else { u });
    let subscribers = extract_subs(r.get("header").unwrap_or(&r));
    let mut tabs = Vec::new();
    crate::account::find_all(&r, "tabRenderer", &mut tabs);
    let mut has_shorts = false;
    let mut has_live = false;
    for t in tabs {
        if let Some(u) = t.pointer("/endpoint/commandMetadata/webCommandMetadata/url").and_then(Value::as_str) {
            if u.ends_with("/shorts") {
                has_shorts = true;
            } else if u.ends_with("/streams") {
                has_live = true;
            }
        }
    }
    let (items, next_tok) = parse_channel_page(&r, &name, id, avatar.as_deref());
    Ok((
        json!({
            "id": id,
            "name": name,
            "handle": handle,
            "subscribers": subscribers,
            "videoCount": Value::Null,
            "avatar": avatar,
            "banner": banner,
            "description": description,
            "hasShorts": has_shorts,
            "hasLive": has_live,
            "items": items,
        }),
        next_tok,
    ))
}

pub async fn channel_more(
    core: &Core,
    token: &str,
    channel: &str,
    channel_id: &str,
    avatar: Option<&str>,
) -> Result<(Vec<Value>, Option<String>)> {
    let r = call(core, "browse", json!({ "continuation": token })).await?;
    Ok(parse_channel_page(&r, channel, channel_id, avatar))
}

/// "1:20:42" -> 4842
fn parse_clock(s: &str) -> Option<u64> {
    let parts: Vec<&str> = s.trim().split(':').collect();
    if parts.len() < 2 {
        return None;
    }
    let mut t = 0u64;
    for p in parts {
        t = t * 60 + p.trim().parse::<u64>().ok()?;
    }
    Some(t)
}

/// Số người đăng ký đọc thẳng từ đầu trang kênh ("504 N người đăng ký").
/// rustypipe đọc nhầm phần số video khi YouTube đổi thứ tự dòng.
pub async fn channel_subs(core: &Core, id: &str) -> Result<Option<u64>> {
    let r = call(core, "browse", json!({ "browseId": id })).await?;
    Ok(extract_subs(&r))
}

fn extract_subs(r: &Value) -> Option<u64> {
    let mut parts = Vec::new();
    crate::account::find_all(r, "metadataParts", &mut parts);
    for ps in parts {
        for p in ps.as_array().into_iter().flatten() {
            if let Some(t) = p.pointer("/text/content").and_then(Value::as_str) {
                if t.contains("đăng ký") || t.to_lowercase().contains("subscriber") {
                    if let Some(n) = parse_vi_count(t) {
                        return Some(n);
                    }
                }
            }
        }
    }
    None
}

/// "504 N người đăng ký" -> 504000, "1,23 Tr" -> 1230000, "2,1 T" -> 2,1 tỷ.
pub fn parse_vi_count(s: &str) -> Option<u64> {
    let s = s.trim();
    let num: String = s.chars().take_while(|c| c.is_ascii_digit() || *c == ',' || *c == '.').collect();
    if num.is_empty() {
        return None;
    }
    let rest = s[num.len()..].trim_start();
    let word = rest.split_whitespace().next().unwrap_or("");
    let mult = match word {
        "N" | "K" | "nghìn" => 1e3,
        "Tr" | "M" | "triệu" => 1e6,
        "T" | "B" | "tỷ" => 1e9,
        _ => 1.0,
    };
    let v: f64 = if mult == 1.0 {
        num.replace(['.', ','], "").parse().ok()?
    } else {
        num.replace('.', "").replace(',', ".").parse().ok()?
    };
    Some((v * mult).round() as u64)
}

/// "...=s900-c-k..." -> "...=s176-c-k..." (ảnh nhỏ, đỡ tốn bộ nhớ iPad cũ)
fn small_avatar(u: &str) -> String {
    if let Some(i) = u.rfind("=s") {
        let rest = &u[i + 2..];
        let n = rest.chars().take_while(char::is_ascii_digit).count();
        if n > 0 {
            return format!("{}=s176{}", &u[..i], &rest[n..]);
        }
    }
    u.to_string()
}

#[cfg(test)]
mod tests {
    use super::parse_vi_count;
    #[test]
    fn vi_counts() {
        assert_eq!(parse_vi_count("504 N người đăng ký"), Some(504_000));
        assert_eq!(parse_vi_count("1,23 Tr người đăng ký"), Some(1_230_000));
        assert_eq!(parse_vi_count("3.215 người đăng ký"), Some(3215));
    }

    #[test]
    fn endscreen_parses() {
        let r = serde_json::json!({"endscreen": {"endscreenRenderer": {"elements": [
            {"endscreenElementRenderer": {"style": "VIDEO", "left": 0.1, "top": 0.2, "width": 0.3, "aspectRatio": 1.7777,
              "startMs": "100000", "endMs": "120000", "title": {"simpleText": "Tiếp"},
              "image": {"thumbnails": [{"url": "https://i.ytimg.com/a.jpg"}]},
              "endpoint": {"watchEndpoint": {"videoId": "abcdefghijk"}}}},
            {"endscreenElementRenderer": {"style": "CHANNEL", "left": 0.6, "top": 0.2, "width": 0.1,
              "startMs": "100000", "endMs": "120000", "endpoint": {"browseEndpoint": {"browseId": "UCx"}}}},
            {"endscreenElementRenderer": {"style": "PLAYLIST", "left": 0.1, "top": 0.5, "width": 0.3,
              "startMs": "100000", "endMs": "120000", "endpoint": {"watchEndpoint": {"videoId": "abcdefghijk", "playlistId": "PL12345"}}}},
            {"endscreenElementRenderer": {"width": 0.0, "startMs": "1", "endMs": "2"}}
        ]}}, "playerConfig": {"audioConfig": {"loudnessDb": 7.5}}});
        let e = super::parse_endscreen(&r);
        assert_eq!(e.len(), 3);
        assert_eq!(e[0]["kind"], "video");
        assert_eq!(e[0]["target"], "abcdefghijk");
        assert_eq!(e[0]["start"], 100.0);
        assert_eq!(e[1]["kind"], "channel");
        assert_eq!(e[2]["kind"], "playlist");
        assert_eq!(e[2]["target"], "PL12345");
    }

    #[test]
    fn loudness_parses() {
        let w = serde_json::json!({"playerConfig": {"audioConfig": {"loudnessDb": 4.2}}});
        assert_eq!(super::parse_loudness(&w), Some(4.2));
        let ios_fmt = serde_json::json!({
            "playerConfig": {"audioConfig": {"trackAbsoluteLoudnessLkfs": -13.0, "loudnessTargetLkfs": -14.0}},
            "streamingData": {"adaptiveFormats": [{"itag": 137}, {"itag": 140, "loudnessDb": 0.99}]}
        });
        assert_eq!(super::parse_loudness(&ios_fmt), Some(0.99));
        let ios_cfg = serde_json::json!({"playerConfig": {"audioConfig": {"trackAbsoluteLoudnessLkfs": -12.5, "loudnessTargetLkfs": -14.0}}});
        assert_eq!(super::parse_loudness(&ios_cfg), Some(1.5));
    }

    #[test]
    fn owner_from_watch_page() {
        let r = serde_json::json!({"contents": {"x": [{"videoOwnerRenderer": {
            "title": {"runs": [{"text": "스타뉴스 STARNEWS", "navigationEndpoint": {"browseEndpoint": {"browseId": "UCabcdefghijklmnopqrstuv"}}}]},
            "thumbnail": {"thumbnails": [{"url": "https://yt3.ggpht.com/a=s48-c-k", "width": 48}, {"url": "https://yt3.ggpht.com/a=s900-c-k", "width": 900}]},
            "subscriberCountText": {"simpleText": "336 N người đăng ký"}
        }}]}});
        let o = super::parse_owner(&r);
        assert_eq!(o["channel"], "스타뉴스 STARNEWS");
        assert_eq!(o["channelId"], "UCabcdefghijklmnopqrstuv");
        assert_eq!(o["subscribers"], 336_000);
        assert_eq!(o["avatar"], "https://yt3.ggpht.com/a=s176-c-k");
    }

    #[test]
    fn channel_lockup_videos_and_continuation() {
        let r = serde_json::json!({
            "header": {
                "feedFilterChipBarRenderer": {
                    "contents": [
                        {"chipCloudChipRenderer": {"navigationEndpoint": {"continuationCommand": {"token": "SORT_CHIP_TOK"}}}}
                    ]
                }
            },
            "contents": {
                "twoColumnBrowseResultsRenderer": {
                    "tabs": [{"tabRenderer": {"selected": true, "content": {"richGridRenderer": {"contents": [
                        {"richItemRenderer": {"content": {"lockupViewModel": {
                            "contentType": "LOCKUP_CONTENT_TYPE_VIDEO",
                            "contentId": "vid11111111",
                            "contentImage": {"collectionThumbnailViewModel": {}},
                            "metadata": {"lockupMetadataViewModel": {
                                "title": {"content": "Video kênh mới"},
                                "metadata": {"contentMetadataViewModel": {"metadataRows": [
                                    {"metadataParts": [
                                        {"text": {"content": "22\u{00a0}N lượt xem"}},
                                        {"text": {"content": "10 ngày trước"}}
                                    ]}
                                ]}}
                            }}
                        }}}},
                        {"richItemRenderer": {"content": {"lockupViewModel": {
                            "contentType": "LOCKUP_CONTENT_TYPE_VIDEO",
                            "contentId": "vid22222222",
                            "metadata": {"lockupMetadataViewModel": {
                                "title": {"content": "Livestream cũ"},
                                "metadata": {"contentMetadataViewModel": {"metadataRows": [
                                    {"metadataParts": [
                                        {"text": {"content": "56\u{00a0}N lượt xem"}},
                                        {"text": {"content": "Phát trực tiếp 3 năm trước"}}
                                    ]}
                                ]}}
                            }}
                        }}}},
                        {"continuationItemRenderer": {"continuationEndpoint": {"continuationCommand": {"token": "PAGE2_TOK"}}}}
                    ]}}}}]
                }
            }
        });
        let (items, next) = super::parse_channel_page(&r, "Rick Astley", "UCuAXFkgsw1L7xaCfnd5JJOw", Some("https://yt3/a.jpg"));
        assert_eq!(next.as_deref(), Some("PAGE2_TOK"));
        assert_eq!(items.len(), 2);
        assert_eq!(items[0]["id"], "vid11111111");
        assert_eq!(items[0]["channel"], "Rick Astley");
        assert_eq!(items[0]["channelId"], "UCuAXFkgsw1L7xaCfnd5JJOw");
        assert_eq!(items[0]["avatar"], "https://yt3/a.jpg");
        assert_eq!(items[0]["viewsText"], "22\u{00a0}N lượt xem");
        assert_eq!(items[0]["dateText"], "10 ngày trước");
        assert_eq!(items[1]["dateText"], "Phát trực tiếp 3 năm trước");
    }
}
