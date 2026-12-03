//! Đăng nhập tài khoản Google (YouTube) và dữ liệu của tài khoản.
//!
//! Giống Stream Tube: đăng nhập bằng mã thiết bị của app YouTube cho TV. App hiện
//! mã, người dùng mở youtube.com/activate (trên iPad hoặc điện thoại), nhập mã rồi
//! chọn tài khoản. Mã truy cập do rustypipe lưu và tự làm mới. Có nó thì:
//! - trình phát dùng client TV đã đăng nhập khi client ẩn danh bị chặn
//!   ("xác nhận bạn không phải bot", video giới hạn độ tuổi…);
//! - xem được trang chủ đề xuất riêng, kênh đã đăng ký, video mới của kênh đăng ký,
//!   playlist của bạn, video đã thích, xem sau; bấm thích và đăng ký kênh.
//!
//! Dữ liệu tài khoản lấy qua API Innertube của client TV (TVHTML5), giống
//! src/api/auth.rs của Stream Tube.

use crate::Core;
use anyhow::{anyhow, bail, Result};
use rustypipe::client::{ClientType, OauthDeviceCode};
use serde_json::{json, Value};
use std::sync::Arc;

const TV_VERSION: &str = "7.20251120.13.00";
const TV_UA: &str = "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/25.lts.30.1034943-gold (unlike Gecko), Unknown_TV_Unknown_0/Unknown (Unknown, Unknown)";
const ACTIVATE_URL: &str = "https://www.youtube.com/activate";

pub fn signed_in(core: &Core) -> bool {
    core.rp.query().auth_enabled(ClientType::Tv)
}

// ---------- Đăng nhập ----------

pub async fn start(core: &Arc<Core>) -> Result<Value> {
    let code = core.rp.user_auth_get_code().await?;
    let out = json!({
        "code": code.user_code,
        "url": format!("{ACTIVATE_URL}?user_code={}", urlencoding::encode(&code.user_code)),
        "manual": "youtube.com/activate",
        "interval": code.interval.max(3),
        "expires": code.expires_in,
    });
    *core.login.lock().unwrap() = Some(Arc::new(code));
    Ok(out)
}

/// Kiểm tra mã đã được duyệt chưa. {"done": true, "account": {...}} khi xong.
pub async fn poll(core: &Arc<Core>) -> Result<Value> {
    let code: Option<Arc<OauthDeviceCode>> = core.login.lock().unwrap().clone();
    let Some(code) = code else { bail!("Chưa bắt đầu đăng nhập") };
    if !core.rp.user_auth_login(&code).await? {
        return Ok(json!({"done": false}));
    }
    *core.login.lock().unwrap() = None;
    core.players.lock().await.clear();
    *core.account.lock().unwrap() = None;
    let acc = account(core).await.unwrap_or(Value::Null);
    Ok(json!({"done": true, "account": acc}))
}

pub async fn logout(core: &Arc<Core>) -> Result<Value> {
    let _ = core.rp.user_auth_logout().await;
    *core.account.lock().unwrap() = None;
    core.players.lock().await.clear();
    Ok(Value::Null)
}

pub async fn status(core: &Arc<Core>) -> Result<Value> {
    if !signed_in(core) {
        return Ok(json!({"signedIn": false}));
    }
    let acc = account(core).await.ok();
    Ok(json!({"signedIn": true, "account": acc}))
}

async fn account(core: &Arc<Core>) -> Result<Value> {
    if let Some(a) = core.account.lock().unwrap().clone() {
        return Ok(a);
    }
    let r = tv_call(core, "account/accounts_list", json!({ "accountReadMask": { "returnOwner": true } })).await?;
    let item = find(&r, "accountItem").or_else(|| find(&r, "accountItemRenderer")).unwrap_or(&r);
    let name = item.get("accountName").map(text).filter(|s| !s.is_empty()).unwrap_or_else(|| "Tài khoản YouTube".into());
    let handle = item.get("channelHandle").map(text).filter(|s| !s.is_empty());
    let avatar = item.get("accountPhoto").and_then(best_thumb);
    let a = json!({"name": name, "handle": handle, "avatar": avatar});
    *core.account.lock().unwrap() = Some(a.clone());
    Ok(a)
}

// ---------- Gọi API của client TV ----------

async fn tv_call(core: &Core, endpoint: &str, mut body: Value) -> Result<Value> {
    if !signed_in(core) {
        bail!("Chưa đăng nhập tài khoản Google");
    }
    let token = core.rp.user_auth_access_token().await.map_err(|e| anyhow!("Phiên đăng nhập hết hạn, hãy đăng nhập lại ({e})"))?;
    body["context"] = json!({ "client": { "clientName": "TVHTML5", "clientVersion": TV_VERSION, "hl": "vi", "gl": "VN" } });
    let resp = core
        .http
        .post(format!("https://www.youtube.com/youtubei/v1/{endpoint}?prettyPrint=false"))
        .header("User-Agent", TV_UA)
        .header("Authorization", format!("Bearer {token}"))
        .header("X-YouTube-Client-Name", "7")
        .header("X-YouTube-Client-Version", TV_VERSION)
        .header("Origin", "https://www.youtube.com")
        .timeout(std::time::Duration::from_secs(25))
        .json(&body)
        .send()
        .await?;
    let status = resp.status();
    let v: Value = resp.json().await.unwrap_or(Value::Null);
    if !status.is_success() {
        let msg = v.pointer("/error/message").and_then(Value::as_str).unwrap_or("");
        bail!("YouTube trả về {status} {msg}");
    }
    Ok(v)
}

async fn browse(core: &Core, body: Value) -> Result<Value> {
    tv_call(core, "browse", body).await
}

/// Một trang video của tài khoản: {"items": [...], "pager": id?}
fn page(core: &Core, r: &Value) -> Value {
    let (items, cont) = collect(r);
    let pager = cont.and_then(|c| crate::api::store_pager(core, crate::api::Pager::Tv(c)));
    json!({"items": items, "pager": pager})
}

pub async fn more(core: &Core, token: &str) -> Result<(Vec<Value>, Option<String>)> {
    let r = browse(core, json!({ "continuation": token })).await?;
    let (mut items, cont) = collect(&r);
    fix_owners(core, &mut items).await;
    Ok((items, cont))
}

static OWNERS: std::sync::Mutex<Option<std::collections::HashMap<String, (String, String)>>> = std::sync::Mutex::new(None);

/// Giao diện TV đôi khi ghi tên nghệ sĩ (của bài hát) thay cho kênh đăng video.
/// Hỏi oEmbed (nhẹ, không cần đăng nhập) để lấy đúng kênh đã đăng.
async fn fix_owners(core: &Core, items: &mut [Value]) {
    let ids: Vec<String> = items
        .iter()
        .filter(|v| v["type"] == "video")
        .filter_map(|v| v["id"].as_str().map(str::to_string))
        .filter(|id| !OWNERS.lock().unwrap().get_or_insert_with(Default::default).contains_key(id))
        .collect();
    let jobs = ids.into_iter().map(|id| async move {
        let r: Value = core
            .http
            .get("https://www.youtube.com/oembed")
            .query(&[("url", format!("https://www.youtube.com/watch?v={id}")), ("format", "json".into())])
            .timeout(std::time::Duration::from_secs(6))
            .send()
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
    let got = futures::future::join_all(jobs).await;
    {
        let mut m = OWNERS.lock().unwrap();
        let m = m.get_or_insert_with(Default::default);
        if m.len() > 3000 {
            m.clear();
        }
        for (id, name, handle) in got.into_iter().flatten() {
            m.insert(id, (name, handle));
        }
    }
    let m = OWNERS.lock().unwrap();
    let Some(m) = m.as_ref() else { return };
    for v in items.iter_mut() {
        let Some((name, handle)) = v["id"].as_str().and_then(|id| m.get(id)) else { continue };
        let differs = v["channel"].as_str() != Some(name.as_str());
        if differs {
            v["channel"] = json!(name);
        }
        if !handle.is_empty() && (differs || !v["channelId"].is_string()) {
            v["channelId"] = json!(handle);
        }
    }
    drop(m);
    fill_avatars(core, items).await;
}

/// Thẻ của giao diện TV không kèm ảnh kênh: tìm ảnh theo mã kênh, như Stream Tube
/// (auth.rs: fill_avatars). Kết quả được nhớ nên chỉ chậm ở lần đầu.
async fn fill_avatars(core: &Core, items: &mut [Value]) {
    let mut ids: Vec<String> = Vec::new();
    for v in items.iter() {
        if v["avatar"].is_string() {
            continue;
        }
        if let Some(c) = v["channelId"].as_str() {
            if !ids.iter().any(|x| x == c) {
                ids.push(c.to_string());
            }
        }
    }
    let jobs = ids.iter().map(|id| async move {
        let a = tokio::time::timeout(std::time::Duration::from_secs(8), crate::livechat::channel_avatar(core, id)).await;
        match a {
            Ok(Ok(a)) => a.map(|a| (id.clone(), a)),
            Ok(Err(e)) => {
                crate::tlog!("[ảnh kênh] {id}: {e:#}");
                None
            }
            Err(_) => None,
        }
    });
    let found: std::collections::HashMap<String, String> =
        futures::future::join_all(jobs).await.into_iter().flatten().collect();
    for v in items.iter_mut() {
        if v["avatar"].is_string() {
            continue;
        }
        if let Some(a) = v["channelId"].as_str().and_then(|c| found.get(c)) {
            v["avatar"] = json!(a);
        }
    }
}

/// "home" | "subs" | "history" | "liked" | "later"
pub async fn feed(core: &Arc<Core>, which: &str) -> Result<Value> {
    let id = match which {
        "home" => "FEwhat_to_watch",
        "subs" => "FEsubscriptions",
        "history" => "FEhistory",
        "liked" => "VLLL",
        "later" => "VLWL",
        "music" => "FEtopics_music",
        _ => bail!("không có mục {which}"),
    };
    let r = browse(core, json!({ "browseId": id })).await?;
    let (mut items, cont) = collect(&r);
    fix_owners(core, &mut items).await;
    let pager = cont.and_then(|c| crate::api::store_pager(core, crate::api::Pager::Tv(c)));
    Ok(json!({"items": items, "pager": pager}))
}

/// Kênh mà tài khoản đã đăng ký.
pub async fn channels(core: &Arc<Core>) -> Result<Value> {
    let r = browse(core, json!({ "browseId": "FEsubscriptions" })).await?;
    let mut tabs = Vec::new();
    find_all(&r, "tabRenderer", &mut tabs);
    let mut out: Vec<Value> = Vec::new();
    for t in tabs {
        let Some(ep) = t.pointer("/endpoint/browseEndpoint").or_else(|| find(t, "browseEndpoint")) else { continue };
        let id = ep
            .get("browseId")
            .and_then(Value::as_str)
            .filter(|b| b.starts_with("UC"))
            .map(str::to_string)
            .or_else(|| ep.get("params").and_then(Value::as_str).and_then(channel_id_from_params));
        let Some(id) = id else { continue };
        if out.iter().any(|c| c["id"] == id) {
            continue;
        }
        let name = t.get("title").map(text).unwrap_or_default();
        let avatar = t.get("thumbnail").and_then(best_thumb);
        out.push(json!({"type": "channel", "id": id, "title": name, "avatar": avatar}));
    }
    Ok(json!(out))
}

/// Playlist của tài khoản (tự tạo và đã lưu).
pub async fn playlists(core: &Arc<Core>) -> Result<Value> {
    let r = browse(core, json!({ "browseId": "FEplaylist_aggregation" })).await?;
    let mut tiles = Vec::new();
    find_all(&r, "tileRenderer", &mut tiles);
    let mut out: Vec<Value> = Vec::new();
    for t in tiles {
        if t.get("contentType").and_then(Value::as_str) != Some("TILE_CONTENT_TYPE_PLAYLIST") {
            continue;
        }
        let Some(id) = t.get("contentId").and_then(Value::as_str) else { continue };
        if out.iter().any(|p| p["id"] == id) {
            continue;
        }
        let md = t.pointer("/metadata/tileMetadataRenderer");
        let title = md.and_then(|m| m.get("title")).map(text).unwrap_or_default();
        let mut lines = Vec::new();
        if let Some(m) = md {
            find_all(m, "lineItemRenderer", &mut lines);
        }
        let sub: Vec<String> = lines.iter().filter_map(|l| l.get("text").map(text)).filter(|s| !s.trim().is_empty() && s.trim() != "•").collect();
        let thumb = t.pointer("/header/tileHeaderRenderer/thumbnail").and_then(best_thumb);
        out.push(json!({"type": "playlist", "id": id, "title": title, "thumb": thumb, "countText": sub.join(" • ")}));
    }
    Ok(json!(out))
}

/// Một playlist như tài khoản thấy (xem được cả playlist riêng tư).
pub async fn playlist(core: &Arc<Core>, id: &str) -> Result<Value> {
    let r = browse(core, json!({ "browseId": format!("VL{id}") })).await?;
    let title = find(&r, "entityMetadataRenderer").and_then(|m| m.get("title")).map(text).unwrap_or_default();
    let mut p = page(core, &r);
    p["title"] = json!(title);
    p["id"] = json!(id);
    Ok(p)
}

/// kind: "like" | "dislike" | "removelike"
pub async fn like(core: &Arc<Core>, video: &str, kind: &str) -> Result<Value> {
    if !["like", "dislike", "removelike"].contains(&kind) {
        bail!("kiểu không hợp lệ");
    }
    tv_call(core, &format!("like/{kind}"), json!({ "target": { "videoId": video } })).await?;
    Ok(Value::Null)
}

/// Thêm / bỏ video khỏi danh sách "Xem sau" của tài khoản.
pub async fn later_edit(core: &Arc<Core>, video: &str, add: bool) -> Result<Value> {
    let action = if add {
        json!({ "action": "ACTION_ADD_VIDEO", "addedVideoId": video })
    } else {
        json!({ "action": "ACTION_REMOVE_VIDEO_BY_VIDEO_ID", "removedVideoId": video })
    };
    tv_call(core, "browse/edit_playlist", json!({ "playlistId": "WL", "actions": [action] })).await?;
    Ok(Value::Null)
}

pub async fn subscribe(core: &Arc<Core>, channel: &str, on: bool) -> Result<Value> {
    let ep = if on { "subscription/subscribe" } else { "subscription/unsubscribe" };
    tv_call(core, ep, json!({ "channelIds": [channel] })).await?;
    Ok(Value::Null)
}

// ---------- Đọc JSON của Innertube ----------

pub fn text(v: &Value) -> String {
    if let Some(s) = v.as_str() {
        return s.to_string();
    }
    if let Some(s) = v.get("simpleText").and_then(Value::as_str) {
        return s.to_string();
    }
    if let Some(runs) = v.get("runs").and_then(Value::as_array) {
        return runs.iter().filter_map(|r| r.get("text").and_then(Value::as_str)).collect();
    }
    if let Some(s) = v.get("content").and_then(Value::as_str) {
        return s.to_string();
    }
    String::new()
}

pub fn find<'a>(v: &'a Value, key: &str) -> Option<&'a Value> {
    match v {
        Value::Object(m) => m.get(key).or_else(|| m.values().find_map(|c| find(c, key))),
        Value::Array(a) => a.iter().find_map(|c| find(c, key)),
        _ => None,
    }
}

pub fn find_all<'a>(v: &'a Value, key: &str, out: &mut Vec<&'a Value>) {
    match v {
        Value::Object(m) => {
            for (k, c) in m {
                if k == key {
                    out.push(c);
                } else {
                    find_all(c, key, out);
                }
            }
        }
        Value::Array(a) => a.iter().for_each(|c| find_all(c, key, out)),
        _ => {}
    }
}

fn fix_url(u: &str) -> String {
    match u.strip_prefix("//") {
        Some(r) => format!("https://{r}"),
        None => u.to_string(),
    }
}

pub fn best_thumb(v: &Value) -> Option<String> {
    let arr = v.get("thumbnails").or_else(|| v.get("sources")).and_then(Value::as_array)?;
    let w = |t: &&Value| t.get("width").and_then(Value::as_u64).unwrap_or(0);
    let best = arr.iter().filter(|t| w(t) >= 320).min_by_key(w).or_else(|| arr.iter().max_by_key(w))?;
    best.get("url").and_then(Value::as_str).map(fix_url)
}

const AD_KEYS: &[&str] = &["adSlotRenderer", "inFeedAdLayoutRenderer", "promotedSparklesWebRenderer", "adBadgeRenderer"];

fn is_ad(v: &Value) -> bool {
    match v {
        Value::Object(m) => m.iter().any(|(k, c)| {
            AD_KEYS.contains(&k.as_str())
                || ((k == "style" || k == "badgeStyle") && matches!(c.as_str(), Some("BADGE_STYLE_TYPE_AD" | "BADGE_STYLE_TYPE_AD_INFO")))
                || is_ad(c)
        }),
        Value::Array(a) => a.iter().any(is_ad),
        _ => false,
    }
}

/// "1:02:03" -> 3723
fn parse_duration(s: &str) -> Option<u64> {
    let s = s.trim();
    if s.is_empty() || !s.contains(':') {
        return None;
    }
    let mut total = 0u64;
    for part in s.split(':') {
        total = total * 60 + part.trim().parse::<u64>().ok()?;
    }
    Some(total)
}

/// Lấy id kênh "UC…" ra khỏi params (protobuf base64) của trang đăng ký.
fn channel_id_from_params(params: &str) -> Option<String> {
    let p = params.replace("%3D", "=").replace("%3d", "=");
    let bytes = b64(p.trim_end_matches('='))?;
    let s = String::from_utf8_lossy(&bytes);
    let i = s.find("UC")?;
    let id: String = s[i..].chars().take(24).collect();
    (id.len() == 24 && id.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')).then_some(id)
}

fn b64(s: &str) -> Option<Vec<u8>> {
    let val = |c: u8| -> Option<u32> {
        Some(match c {
            b'A'..=b'Z' => c - b'A',
            b'a'..=b'z' => c - b'a' + 26,
            b'0'..=b'9' => c - b'0' + 52,
            b'+' | b'-' => 62,
            b'/' | b'_' => 63,
            _ => return None,
        } as u32)
    };
    let mut out = Vec::new();
    let (mut acc, mut bits) = (0u32, 0);
    for c in s.bytes() {
        acc = (acc << 6) | val(c)?;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push((acc >> bits) as u8);
            acc &= (1 << bits) - 1;
        }
    }
    Some(out)
}

/// Video (thẻ "tile" của giao diện TV và các renderer thường) + mã trang tiếp theo.
pub fn collect(v: &Value) -> (Vec<Value>, Option<String>) {
    let mut items = Vec::new();
    let mut cont = None;
    let mut seen = std::collections::HashSet::new();
    walk(v, &mut items, &mut cont, &mut seen);
    (items, cont)
}

fn walk(v: &Value, items: &mut Vec<Value>, cont: &mut Option<String>, seen: &mut std::collections::HashSet<String>) {
    match v {
        Value::Object(m) => {
            for (k, c) in m {
                if AD_KEYS.contains(&k.as_str()) {
                    continue;
                }
                let it = match k.as_str() {
                    "tileRenderer" => parse_tile(c),
                    "videoRenderer" | "gridVideoRenderer" | "compactVideoRenderer" | "playlistVideoRenderer" => parse_video(c),
                    "nextContinuationData" | "continuationCommand" => {
                        if let Some(t) = c.get("continuation").or_else(|| c.get("token")).and_then(Value::as_str) {
                            *cont = Some(t.to_string());
                        }
                        None
                    }
                    _ => {
                        walk(c, items, cont, seen);
                        None
                    }
                };
                if let Some(it) = it {
                    if seen.insert(it["id"].as_str().unwrap_or("").to_string()) {
                        items.push(it);
                    }
                }
            }
        }
        Value::Array(a) => a.iter().for_each(|c| walk(c, items, cont, seen)),
        _ => {}
    }
}

fn parse_video(r: &Value) -> Option<Value> {
    if is_ad(r) {
        return None;
    }
    let id = r.get("videoId")?.as_str()?;
    let title = r.get("title").or_else(|| r.get("headline")).map(text).unwrap_or_default();
    let owner = r.get("ownerText").or_else(|| r.get("longBylineText")).or_else(|| r.get("shortBylineText"));
    let channel = owner.map(text).filter(|s| !s.is_empty());
    let channel_id = owner.and_then(|o| o.pointer("/runs/0/navigationEndpoint/browseEndpoint/browseId")).and_then(Value::as_str);
    let mut dur = r.get("lengthText").map(text);
    if dur.as_deref().map_or(true, str::is_empty) {
        let mut ov = Vec::new();
        find_all(r, "thumbnailOverlayTimeStatusRenderer", &mut ov);
        dur = ov.first().and_then(|o| o.get("text")).map(text);
    }
    let views = r.get("shortViewCountText").or_else(|| r.get("viewCountText")).map(text).filter(|s| !s.is_empty());
    let date = r.get("publishedTimeText").map(text).filter(|s| !s.is_empty());
    Some(json!({
        "type": "video", "id": id, "title": title,
        "duration": dur.as_deref().and_then(parse_duration),
        "viewsText": views, "dateText": date,
        "channel": channel, "channelId": channel_id,
    }))
}

fn parse_tile(t: &Value) -> Option<Value> {
    if is_ad(t) {
        return None;
    }
    let ctype = t.get("contentType").and_then(Value::as_str).unwrap_or("");
    if !ctype.is_empty() && ctype != "TILE_CONTENT_TYPE_VIDEO" {
        return None;
    }
    let id = t
        .get("contentId")
        .and_then(Value::as_str)
        .or_else(|| t.pointer("/onSelectCommand/watchEndpoint/videoId").and_then(Value::as_str))?;
    let meta = t.pointer("/metadata/tileMetadataRenderer")?;
    let title = meta.get("title").map(text).unwrap_or_default();
    let mut overlays = Vec::new();
    find_all(t, "thumbnailOverlayTimeStatusRenderer", &mut overlays);
    let badge = overlays.first().and_then(|o| o.get("text")).map(text);
    let live = overlays.iter().any(|o| o.get("style").and_then(Value::as_str) == Some("LIVE"));
    let mut parts: Vec<String> = Vec::new();
    let mut channel_id: Option<String> = None;
    for line in meta.get("lines").and_then(Value::as_array).into_iter().flatten() {
        for item in line.pointer("/lineRenderer/items").and_then(Value::as_array).into_iter().flatten() {
            let r = item.get("lineItemRenderer").unwrap_or(item);
            if channel_id.is_none() {
                channel_id = find(r, "browseEndpoint").and_then(|b| b.get("browseId")).and_then(Value::as_str).map(str::to_string);
            }
            let tx = r.get("text").map(text).unwrap_or_default();
            let tx = tx.trim().trim_matches('•').trim().to_string();
            if !tx.is_empty() {
                parts.push(tx);
            }
        }
    }
    if channel_id.is_none() {
        let mut eps = Vec::new();
        find_all(t, "browseEndpoint", &mut eps);
        channel_id = eps.iter().filter_map(|b| b.get("browseId").and_then(Value::as_str)).find(|b| b.starts_with("UC")).map(str::to_string);
    }
    let lower = |p: &String| p.to_lowercase();
    let is_date = |p: &String| {
        let l = lower(p);
        ["trước", "ago", "phát trực tiếp", "streamed", "đã công chiếu"].iter().any(|w| l.contains(w))
    };
    let is_views = |p: &String| {
        let l = lower(p);
        l.contains("lượt xem") || l.contains("view") || l.contains("đang xem") || l.contains("watching")
    };
    let date = parts.iter().find(|p| is_date(p)).cloned();
    let views = parts.iter().find(|p| is_views(p)).cloned();
    let channel = parts.iter().find(|p| Some(*p) != views.as_ref() && Some(*p) != date.as_ref()).cloned();
    Some(json!({
        "type": "video", "id": id, "title": title,
        "duration": badge.as_deref().and_then(parse_duration),
        "viewsText": views, "dateText": date, "live": live,
        "channel": channel, "channelId": channel_id,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tile_parses() {
        let t = json!({"tileRenderer": {
            "contentType": "TILE_CONTENT_TYPE_VIDEO", "contentId": "dQw4w9WgXcQ",
            "header": {"tileHeaderRenderer": {"thumbnailOverlays": [{"thumbnailOverlayTimeStatusRenderer": {"text": {"simpleText": "3:33"}}}]}},
            "metadata": {"tileMetadataRenderer": {"title": {"simpleText": "Bài hát"}, "lines": [
                {"lineRenderer": {"items": [{"lineItemRenderer": {"text": {"runs": [{"text": "Kênh A", "navigationEndpoint": {"browseEndpoint": {"browseId": "UCabcdefghijklmnopqrstuv"}}}]}}}]}},
                {"lineRenderer": {"items": [{"lineItemRenderer": {"text": {"simpleText": "1,2 Tr lượt xem"}}}, {"lineItemRenderer": {"text": {"simpleText": "•"}}}, {"lineItemRenderer": {"text": {"simpleText": "3 năm trước"}}}]}}
            ]}}
        }, "nextContinuationData": {"continuation": "TOK"}});
        let (items, cont) = collect(&json!({"contents": [t]}));
        assert_eq!(cont.as_deref(), Some("TOK"));
        assert_eq!(items.len(), 1);
        let v = &items[0];
        assert_eq!(v["id"], "dQw4w9WgXcQ");
        assert_eq!(v["duration"], 213);
        assert_eq!(v["channel"], "Kênh A");
        assert_eq!(v["channelId"], "UCabcdefghijklmnopqrstuv");
        assert_eq!(v["viewsText"], "1,2 Tr lượt xem");
        assert_eq!(v["dateText"], "3 năm trước");
    }

    #[test]
    fn params_channel() {
        // "\x12\x18UCabcdefghijklmnopqrstuv" base64
        let raw = b"\x12\x18UCabcdefghijklmnopqrstuv";
        let enc = {
            const A: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
            let mut s = String::new();
            for ch in raw.chunks(3) {
                let n = ch.iter().enumerate().fold(0u32, |a, (i, b)| a | (*b as u32) << (16 - 8 * i));
                for i in 0..=ch.len() {
                    s.push(A[(n >> (18 - 6 * i) & 63) as usize] as char);
                }
            }
            s
        };
        assert_eq!(channel_id_from_params(&enc).as_deref(), Some("UCabcdefghijklmnopqrstuv"));
    }
}

// ---------- Báo lịch sử xem về tài khoản (như Stream Tube: src/api/web/reporting.rs) ----------
//
// Lấy player của client TV bằng tài khoản để có URL videostats, rồi gửi các "ping"
// giống trình phát của YouTube: một ping playback lúc bắt đầu, rồi watchtime ở giây
// 10, 20, 30 và sau đó mỗi 40 giây. YouTube dựa vào đó ghi video vào Lịch sử xem.

struct Watch {
    id: String,
    playback: String,
    watchtime: String,
    cpn: String,
    len: f64,
    started: std::time::Instant,
    last_ping: std::time::Instant,
    last_cmt: f64,
    pings: u32,
}

static WATCH: tokio::sync::Mutex<Option<Watch>> = tokio::sync::Mutex::const_new(None);

fn cpn() -> String {
    const A: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    let mut x = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos() as u64).unwrap_or(7) | 1;
    (0..16)
        .map(|_| {
            x ^= x << 13;
            x ^= x >> 7;
            x ^= x << 17;
            A[(x % 64) as usize] as char
        })
        .collect()
}

impl Watch {
    async fn ping(&self, core: &Core, base: &str, fields: &[(&str, String)]) -> Result<()> {
        let base = base.replacen("https://s.youtube.com/", "https://www.youtube.com/", 1);
        if !base.starts_with("https://www.youtube.com/") {
            bail!("địa chỉ thống kê lạ");
        }
        let rt = self.started.elapsed().as_secs_f64();
        let mut add: Vec<(&str, String)> = vec![
            ("ver", "2".into()),
            ("cpn", self.cpn.clone()),
            ("c", "TVHTML5".into()),
            ("cver", TV_VERSION.into()),
            ("cplayer", "UNIPLAYER".into()),
            ("cplatform", "TV".into()),
            ("cos", "Tizen".into()),
            ("cosver", "2.4.0".into()),
            ("fs", "0".into()),
            ("volume", "100".into()),
            ("muted", "0".into()),
            ("lact", "1200".into()),
            ("len", format!("{:.3}", self.len)),
            ("rt", format!("{rt:.3}")),
        ];
        add.extend(fields.iter().cloned());
        let (path, query) = base.split_once('?').unwrap_or((&base, ""));
        let mut pairs: Vec<(String, String)> = query
            .split('&')
            .filter(|kv| !kv.is_empty())
            .map(|kv| {
                let (k, v) = kv.split_once('=').unwrap_or((kv, ""));
                (k.to_string(), v.to_string())
            })
            .collect();
        for (k, v) in add {
            match pairs.iter_mut().find(|(pk, _)| pk == k) {
                Some(p) => p.1 = v,
                None => pairs.push((k.to_string(), v)),
            }
        }
        let url = format!("{path}?{}", pairs.iter().map(|(k, v)| format!("{k}={v}")).collect::<Vec<_>>().join("&"));
        let token = core.rp.user_auth_access_token().await?;
        let r = core
            .http
            .get(&url)
            .header("Authorization", format!("Bearer {token}"))
            .header("User-Agent", TV_UA)
            .header("Referer", format!("https://www.youtube.com/watch?v={}", self.id))
            .header("Origin", "https://www.youtube.com")
            .timeout(std::time::Duration::from_secs(15))
            .send()
            .await?;
        if !r.status().is_success() {
            bail!("YouTube trả về {}", r.status());
        }
        Ok(())
    }

    async fn report(&mut self, core: &Core, cmt: f64, playing: bool, last: bool) -> Result<()> {
        let st = if cmt >= self.last_cmt && cmt - self.last_cmt < 120.0 { self.last_cmt } else { cmt };
        let rtn = self.started.elapsed().as_secs_f64().max(1.0);
        let mut f = vec![
            ("cmt", format!("{cmt:.3}")),
            ("st", format!("{st:.3}")),
            ("et", format!("{cmt:.3}")),
            ("state", if playing { "playing" } else { "paused" }.to_string()),
            ("rtn", format!("{rtn:.0}")),
            ("rti", format!("{rtn:.0}")),
            ("idpj", "-1".into()),
            ("ldpj", "-1".into()),
        ];
        if last {
            f.push(("final", "1".into()));
        }
        self.last_ping = std::time::Instant::now();
        let url = self.watchtime.clone();
        self.ping(core, &url, &f).await?;
        self.last_cmt = cmt;
        self.pings += 1;
        Ok(())
    }

    fn due(&self) -> bool {
        let every = if self.pings < 3 { 10 } else { 40 };
        self.last_ping.elapsed() >= std::time::Duration::from_secs(every)
    }
}

/// Bắt đầu xem `id` ở `pos` giây: báo YouTube (chỉ khi đã đăng nhập).
pub async fn watch_start(core: &Arc<Core>, id: &str, pos: f64, len: f64) -> Result<Value> {
    let mut g = WATCH.lock().await;
    if let Some(mut w) = g.take() {
        let c = w.last_cmt;
        let _ = w.report(core, c, false, true).await;
    }
    if !signed_in(core) || id.len() != 11 {
        return Ok(json!({"reporting": false}));
    }
    let r = tv_call(core, "player", json!({ "videoId": id, "contentCheckOk": true, "racyCheckOk": true })).await?;
    let url = |k: &str| r.pointer(&format!("/playbackTracking/{k}/baseUrl")).and_then(Value::as_str).map(str::to_string);
    let (Some(playback), Some(watchtime)) = (url("videostatsPlaybackUrl"), url("videostatsWatchtimeUrl")) else {
        crate::tlog!("[lịch sử] player TV không có playbackTracking");
        return Ok(json!({"reporting": false}));
    };
    let len = r
        .pointer("/videoDetails/lengthSeconds")
        .and_then(Value::as_str)
        .and_then(|s| s.parse::<f64>().ok())
        .filter(|l| *l > 0.0)
        .unwrap_or(len);
    let now = std::time::Instant::now();
    let w = Watch { id: id.to_string(), playback, watchtime, cpn: cpn(), len, started: now, last_ping: now, last_cmt: pos, pings: 0 };
    let pb = w.playback.clone();
    w.ping(core, &pb, &[("cmt", format!("{pos:.3}")), ("rtn", "0".into()), ("state", "playing".into())]).await?;
    crate::tlog!("[lịch sử] đã báo bắt đầu xem {id}");
    *g = Some(w);
    Ok(json!({"reporting": true}))
}

/// Tiến độ xem (gọi vài giây một lần). `stop`: rời video (báo lần cuối).
pub async fn watch_progress(core: &Arc<Core>, id: &str, pos: f64, playing: bool, stop: bool) -> Result<Value> {
    let mut g = WATCH.lock().await;
    let Some(w) = g.as_mut().filter(|w| w.id == id) else { return Ok(Value::Null) };
    if stop {
        let mut w = g.take().unwrap();
        w.report(core, pos, false, true).await?;
        return Ok(Value::Null);
    }
    // vừa tua: bắt đầu đoạn mới, không tính phần nhảy qua
    if (pos - w.last_cmt).abs() > 60.0 || pos < w.last_cmt {
        w.last_cmt = pos;
    }
    if w.due() {
        if let Err(e) = w.report(core, pos, playing, false).await {
            crate::tlog!("[lịch sử] lỗi báo tiến độ: {e:#}");
        }
    }
    Ok(Value::Null)
}
