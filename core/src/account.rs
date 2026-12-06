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

pub async fn tv_call(core: &Core, endpoint: &str, mut body: Value) -> Result<Value> {
    if !signed_in(core) {
        bail!("Chưa đăng nhập tài khoản Google");
    }
    let token = core.rp.user_auth_access_token().await.map_err(|e| anyhow!("Phiên đăng nhập hết hạn, hãy đăng nhập lại ({e})"))?;
    body["context"] = json!({ "client": { "clientName": "TVHTML5", "clientVersion": TV_VERSION, "hl": "vi", "gl": "VN" } });
    let rb = core
        .http
        .post(format!("https://www.youtube.com/youtubei/v1/{endpoint}?prettyPrint=false"))
        .header("User-Agent", TV_UA)
        .header("Authorization", format!("Bearer {token}"))
        .header("X-YouTube-Client-Name", "7")
        .header("X-YouTube-Client-Version", TV_VERSION)
        .header("Origin", "https://www.youtube.com")
        .timeout(std::time::Duration::from_secs(25))
        .json(&body);
    let resp = crate::send_retry(rb).await?;
    let status = resp.status();
    let v: Value = resp.json().await.unwrap_or(Value::Null);
    if !status.is_success() {
        let msg = v.pointer("/error/message").and_then(Value::as_str).unwrap_or("");
        crate::tlog!("tv_call {} failed: {} {}", endpoint, status, msg);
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
    crate::web::fix_owners(core, &mut items).await;
    Ok((items, cont))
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
    crate::web::fix_owners(core, &mut items).await;
    if which == "subs" {
        items = crate::api::spread_by_channel(items);
    }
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

/// Thêm / bỏ video khỏi một playlist bất kỳ (mặc định "WL" = Xem sau).
pub async fn playlist_edit(core: &Arc<Core>, playlist_id: &str, video: &str, add: bool) -> Result<Value> {
    if playlist_id.is_empty() || video.is_empty() {
        bail!("Thiếu mã playlist hoặc video");
    }
    let action = if add {
        json!({ "action": "ACTION_ADD_VIDEO", "addedVideoId": video })
    } else {
        json!({ "action": "ACTION_REMOVE_VIDEO_BY_VIDEO_ID", "removedVideoId": video })
    };
    tv_call(core, "browse/edit_playlist", json!({ "playlistId": playlist_id, "actions": [action] })).await?;
    Ok(Value::Null)
}

/// Thêm / bỏ video khỏi danh sách "Xem sau" của tài khoản.
pub async fn later_edit(core: &Arc<Core>, video: &str, add: bool) -> Result<Value> {
    playlist_edit(core, "WL", video, add).await
}

/// Tạo playlist mới (và thêm sẵn video nếu có).
pub async fn playlist_create(core: &Arc<Core>, title: &str, privacy: &str, video: &str) -> Result<Value> {
    let title = title.trim();
    if title.is_empty() {
        bail!("Tên playlist không được trống");
    }
    let privacy = match privacy {
        "PUBLIC" | "UNLISTED" | "PRIVATE" => privacy,
        _ => "PRIVATE",
    };
    let mut body = json!({ "title": title, "privacyStatus": privacy });
    if !video.is_empty() {
        body["videoIds"] = json!([video]);
    }
    let r = tv_call(core, "playlist/create", body).await?;
    Ok(json!({ "id": r.get("playlistId").and_then(Value::as_str).unwrap_or("") }))
}

/// Gửi phản hồi "Không quan tâm" lên tài khoản (nếu có token).
pub async fn not_interested(core: &Arc<Core>, token: &str) -> Result<Value> {
    if token.is_empty() || !signed_in(core) {
        return Ok(Value::Null);
    }
    tv_call(core, "feedback", json!({ "feedbackTokens": [token] })).await?;
    Ok(Value::Null)
}

fn pb_varint(buf: &mut Vec<u8>, mut v: u64) {
    loop {
        if v & !0x7f == 0 {
            buf.push(v as u8);
            return;
        }
        buf.push(((v & 0x7f) as u8) | 0x80);
        v >>= 7;
    }
}

fn pb_bytes(buf: &mut Vec<u8>, tag: u8, data: &[u8]) {
    buf.push(tag);
    pb_varint(buf, data.len() as u64);
    buf.extend_from_slice(data);
}

fn b64_encode(bytes: &[u8], url_safe: bool) -> String {
    const STD: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    const URL: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    let alphabet = if url_safe { URL } else { STD };
    let mut out = String::with_capacity((bytes.len() + 2) / 3 * 4);
    for chunk in bytes.chunks(3) {
        let b0 = chunk[0];
        let b1 = chunk.get(1).copied().unwrap_or(0);
        let b2 = chunk.get(2).copied().unwrap_or(0);
        out.push(alphabet[(b0 >> 2) as usize] as char);
        out.push(alphabet[(((b0 & 0x03) << 4) | (b1 >> 4)) as usize] as char);
        if chunk.len() > 1 {
            out.push(alphabet[(((b1 & 0x0f) << 2) | (b2 >> 6)) as usize] as char);
        } else if !url_safe {
            out.push('=');
        }
        if chunk.len() > 2 {
            out.push(alphabet[(b2 & 0x3f) as usize] as char);
        } else if !url_safe {
            out.push('=');
        }
    }
    out
}

fn encode_create_comment_params(video_id: &str) -> String {
    let mut buf = Vec::with_capacity(video_id.len() + 8);
    pb_bytes(&mut buf, 0x12, video_id.as_bytes());
    buf.extend_from_slice(&[0x2a, 0x00, 0x50, 0x07]);
    urlencoding::encode(&b64_encode(&buf, false)).into_owned()
}

fn encode_create_reply_params(video_id: &str, comment_id: &str) -> String {
    let mut buf = Vec::with_capacity(video_id.len() + comment_id.len() + 8);
    pb_bytes(&mut buf, 0x12, video_id.as_bytes());
    pb_bytes(&mut buf, 0x22, comment_id.as_bytes());
    b64_encode(&buf, true)
}

fn encode_comment_detail_token(video_id: &str, comment_id: &str) -> String {
    let mut ro = Vec::with_capacity(comment_id.len() + video_id.len() + 18);
    pb_bytes(&mut ro, 0x12, comment_id.as_bytes());
    ro.extend_from_slice(&[0x22, 0x02, 0x08, 0x00]);
    pb_bytes(&mut ro, 0x32, video_id.as_bytes());
    ro.extend_from_slice(&[0x48, 0x0a, 0x82, 0x01, 0x02, 0x08, 0x01, 0x90, 0x01, 0x02]);

    let mut p = Vec::with_capacity(ro.len() + 8);
    p.extend_from_slice(&[0x0a, 0x00]);
    pb_bytes(&mut p, 0x1a, &ro);
    p.extend_from_slice(&[0x28, 0x00]);

    let mut ctx = Vec::with_capacity(video_id.len() + 4);
    pb_bytes(&mut ctx, 0x12, video_id.as_bytes());

    let mut root = Vec::with_capacity(ctx.len() + p.len() + 8);
    pb_bytes(&mut root, 0x12, &ctx);
    root.extend_from_slice(&[0x18, 0x06]);
    pb_bytes(&mut root, 0x32, &p);

    urlencoding::encode(&b64_encode(&root, false)).into_owned()
}

fn encode_comment_action_params(kind: &str, video_id: &str, comment_id: &str) -> Option<String> {
    let mut buf = Vec::with_capacity(video_id.len() + comment_id.len() + 10);
    match kind {
        "like" => buf.extend_from_slice(&[0x08, 0x05]),
        "dislike" => buf.extend_from_slice(&[0x08, 0x04, 0x10, 0x02]),
        _ => return None,
    }
    pb_bytes(&mut buf, 0x1a, comment_id.as_bytes());
    pb_bytes(&mut buf, 0x2a, video_id.as_bytes());
    Some(b64_encode(&buf, true))
}

fn contains_comment_id(v: &Value, comment_id: &str) -> bool {
    match v {
        Value::Object(m) => m.iter().any(|(k, c)| {
            (k == "commentId" && c.as_str() == Some(comment_id))
                || (k == "commentKey" && c.as_str().is_some_and(|s| s.contains(comment_id)))
                || contains_comment_id(c, comment_id)
        }),
        Value::Array(a) => a.iter().any(|c| contains_comment_id(c, comment_id)),
        Value::String(s) => s == comment_id,
        _ => false,
    }
}

pub async fn comment_post(core: &Arc<Core>, video_id: &str, body_text: &str) -> Result<Value> {
    let body_text = body_text.trim();
    if body_text.is_empty() {
        bail!("Nội dung bình luận không được trống");
    }
    if video_id.len() != 11 {
        bail!("Mã video không hợp lệ");
    }
    let params = encode_create_comment_params(video_id);
    let r = tv_call(core, "comment/create_comment", json!({ "createCommentParams": params, "commentText": body_text })).await?;
    let id = r
        .pointer("/actions/0/createCommentAction/contents/commentThreadRenderer/comment/commentRenderer/commentId")
        .or_else(|| find(&r, "commentId"));
    Ok(json!({ "ok": true, "id": id }))
}

pub async fn comment_reply(core: &Arc<Core>, video_id: &str, comment_id: &str, body_text: &str) -> Result<Value> {
    let body_text = body_text.trim();
    if body_text.is_empty() {
        bail!("Nội dung trả lời không được trống");
    }
    if video_id.len() != 11 || comment_id.is_empty() {
        bail!("Thiếu mã video hoặc bình luận");
    }
    let root_id = comment_id.split('.').next().unwrap_or(comment_id);
    let params = encode_create_reply_params(video_id, root_id);
    tv_call(core, "comment/create_comment_reply", json!({ "createReplyParams": params, "commentText": body_text })).await?;
    Ok(json!({ "ok": true }))
}

fn extract_action_in(v: &Value, toggled: bool) -> Option<String> {
    let order: &[&str] = if toggled {
        &["toggledServiceEndpoint", "defaultServiceEndpoint", "serviceEndpoint", "onTap"]
    } else {
        &["defaultServiceEndpoint", "serviceEndpoint", "onTap", "toggledServiceEndpoint"]
    };
    for key in order {
        if let Some(sub) = find(v, key) {
            if let Some(act) = find(sub, "performCommentActionEndpoint").and_then(|e| e.get("action")).and_then(Value::as_str) {
                return Some(act.to_string());
            }
        }
    }
    find(v, "performCommentActionEndpoint")
        .and_then(|e| e.get("action"))
        .and_then(Value::as_str)
        .map(str::to_string)
}

fn extract_comment_item_action(item: &Value, btn_key: &str, toggled: bool, cmd_key: &str) -> Option<String> {
    if let Some(btn) = find(item, btn_key) {
        if let Some(act) = extract_action_in(btn, toggled) {
            return Some(act);
        }
    }
    find(item, cmd_key)
        .and_then(|cmd| find(cmd, "performCommentActionEndpoint"))
        .and_then(|e| e.get("action"))
        .and_then(Value::as_str)
        .map(str::to_string)
}

fn find_comment_action_token(r: &Value, comment_id: &str, kind: &str) -> Option<String> {
    let (btn_key, toggled, cmd_key) = match kind {
        "like" => ("likeButton", false, "likeCommand"),
        "unlike" => ("likeButton", true, "unlikeCommand"),
        "dislike" => ("dislikeButton", false, "dislikeCommand"),
        "undislike" => ("dislikeButton", true, "undislikeCommand"),
        _ => return None,
    };
    let mut renderers = Vec::new();
    find_all(r, "commentRenderer", &mut renderers);
    for item in renderers {
        if item.get("commentId").and_then(Value::as_str) == Some(comment_id) {
            if let Some(act) = extract_comment_item_action(item, btn_key, toggled, cmd_key) {
                return Some(act);
            }
        }
    }
    for key in ["commentThreadRenderer", "commentViewModel", "commentEntityPayload", "engagementToolbarSurfaceEntityPayload"] {
        let mut list = Vec::new();
        find_all(r, key, &mut list);
        for item in list {
            if contains_comment_id(item, comment_id) {
                if let Some(act) = extract_comment_item_action(item, btn_key, toggled, cmd_key) {
                    return Some(act);
                }
            }
        }
    }
    None
}

pub async fn comment_action(core: &Arc<Core>, video_id: &str, parent_id: &str, comment_id: &str, kind: &str) -> Result<Value> {
    if video_id.len() != 11 || comment_id.is_empty() {
        bail!("Thiếu mã video hoặc bình luận");
    }
    if !matches!(kind, "like" | "unlike" | "dislike" | "undislike") {
        bail!("Thao tác bình luận không hợp lệ");
    }
    let tok = encode_comment_detail_token(video_id, comment_id);
    let detail = tv_call(core, "next", json!({ "continuation": tok })).await?;
    let mut action = find_comment_action_token(&detail, comment_id, kind);
    if action.is_none() && !parent_id.is_empty() && parent_id != comment_id {
        let ptok = encode_comment_detail_token(video_id, parent_id);
        if let Ok(pdetail) = tv_call(core, "next", json!({ "continuation": ptok })).await {
            action = find_comment_action_token(&pdetail, comment_id, kind);
        }
    }
    if action.is_none() {
        action = encode_comment_action_params(kind, video_id, comment_id);
    }
    let Some(action) = action else {
        bail!("Không lấy được mã thao tác cho bình luận này");
    };
    tv_call(core, "comment/perform_comment_action", json!({ "actions": [action] })).await?;
    Ok(json!({ "ok": true }))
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

/// Có nhãn "Chỉ dành cho hội viên" (lockup web: badgeStyle BADGE_MEMBERS_ONLY,
/// thẻ TV / renderer cũ: style BADGE_STYLE_TYPE_MEMBERS_ONLY). Như Stream Tube (#327).
pub fn is_members_only(v: &Value) -> bool {
    match v {
        Value::Object(m) => m.iter().any(|(k, c)| {
            ((k == "style" || k == "badgeStyle") && matches!(c.as_str(), Some("BADGE_MEMBERS_ONLY" | "BADGE_STYLE_TYPE_MEMBERS_ONLY")))
                || is_members_only(c)
        }),
        Value::Array(a) => a.iter().any(is_members_only),
        _ => false,
    }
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

fn extract_feedback_token(v: &Value) -> Option<String> {
    let mut candidates = Vec::new();
    for key in ["menu", "onLongPressCommand"] {
        if let Some(sub) = v.get(key) {
            for item_key in ["menuServiceItemRenderer", "menuNavigationItemRenderer"] {
                let mut items = Vec::new();
                find_all(sub, item_key, &mut items);
                for it in items {
                    if let Some(tok) = find(it, "feedbackEndpoint").and_then(|f| f.get("feedbackToken")).and_then(Value::as_str) {
                        let label = it.get("text").map(text).unwrap_or_default().to_lowercase();
                        if label.contains("không quan tâm") || label.contains("not interested") {
                            return Some(tok.to_string());
                        }
                        candidates.push(tok.to_string());
                    }
                }
            }
            if let Some(tok) = find(sub, "feedbackEndpoint").and_then(|f| f.get("feedbackToken")).and_then(Value::as_str) {
                candidates.push(tok.to_string());
            }
        }
    }
    candidates.into_iter().next()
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
    if dur.as_deref().is_none_or(str::is_empty) {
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
        "members": is_members_only(r),
        "feedbackToken": extract_feedback_token(r),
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
        "members": is_members_only(t),
        "feedbackToken": extract_feedback_token(t),
    }))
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

    #[test]
    fn feedback_and_comment_params() {
        let tile = json!({
            "onLongPressCommand": {
                "menuRenderer": {
                    "items": [
                        {"menuServiceItemRenderer": {"text": {"simpleText": "Không quan tâm"}, "serviceEndpoint": {"feedbackEndpoint": {"feedbackToken": "TOK_NI"}}}}
                    ]
                }
            }
        });
        assert_eq!(extract_feedback_token(&tile).as_deref(), Some("TOK_NI"));

        assert_eq!(encode_create_comment_params("Gp3BRbNSLEA"), "EgtHcDNCUmJOU0xFQSoAUAc%3D");

        let reply_p = encode_create_reply_params("dQw4w9WgXcQ", "UgxABC");
        assert!(!reply_p.is_empty());
        assert!(!reply_p.contains(['=', '+', '/']));

        assert_eq!(
            encode_comment_detail_token("dQw4w9WgXcQ", "UgwPwTibxdgqCHZxktd4AaABAg"),
            "Eg0SC2RRdzR3OVdnWGNRGAYyPQoAGjcSGlVnd1B3VGlieGRncUNIWnhrdGQ0QWFBQkFnIgIIADILZFF3NHc5V2dYY1FICoIBAggBkAECKAA%3D"
        );

        let like_p = encode_comment_action_params("like", "dQw4w9WgXcQ", "UgxABC").unwrap();
        let dislike_p = encode_comment_action_params("dislike", "dQw4w9WgXcQ", "UgxABC").unwrap();
        assert_ne!(like_p, dislike_p);
        assert_eq!(encode_comment_action_params("unlike", "dQw4w9WgXcQ", "UgxABC"), None);
    }

    #[test]
    fn comment_action_tokens() {
        let page = json!({
            "commentThreadRenderer": {
                "comment": {
                    "commentRenderer": {
                        "commentId": "UgxParent",
                        "actionButtons": {
                            "commentActionButtonsRenderer": {
                                "likeButton": {
                                    "toggleButtonRenderer": {
                                        "defaultServiceEndpoint": {"performCommentActionEndpoint": {"action": "ACT_LIKE"}},
                                        "toggledServiceEndpoint": {"performCommentActionEndpoint": {"action": "ACT_UNLIKE"}}
                                    }
                                },
                                "dislikeButton": {
                                    "toggleButtonRenderer": {
                                        "defaultServiceEndpoint": {"performCommentActionEndpoint": {"action": "ACT_DISLIKE"}},
                                        "toggledServiceEndpoint": {"performCommentActionEndpoint": {"action": "ACT_UNDISLIKE"}}
                                    }
                                }
                            }
                        }
                    }
                },
                "replies": {
                    "commentRepliesRenderer": {
                        "contents": [
                            {
                                "commentRenderer": {
                                    "commentId": "UgxParent.Child1",
                                    "actionButtons": {
                                        "commentActionButtonsRenderer": {
                                            "likeButton": {
                                                "toggleButtonRenderer": {
                                                    "defaultServiceEndpoint": {"performCommentActionEndpoint": {"action": "CHILD_LIKE"}},
                                                    "toggledServiceEndpoint": {"performCommentActionEndpoint": {"action": "CHILD_UNLIKE"}}
                                                }
                                            },
                                            "dislikeButton": {
                                                "toggleButtonRenderer": {
                                                    "defaultServiceEndpoint": {"performCommentActionEndpoint": {"action": "CHILD_DISLIKE"}},
                                                    "toggledServiceEndpoint": {"performCommentActionEndpoint": {"action": "CHILD_UNDISLIKE"}}
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        ]
                    }
                }
            }
        });
        assert_eq!(find_comment_action_token(&page, "UgxParent", "like").as_deref(), Some("ACT_LIKE"));
        assert_eq!(find_comment_action_token(&page, "UgxParent", "unlike").as_deref(), Some("ACT_UNLIKE"));
        assert_eq!(find_comment_action_token(&page, "UgxParent", "dislike").as_deref(), Some("ACT_DISLIKE"));
        assert_eq!(find_comment_action_token(&page, "UgxParent", "undislike").as_deref(), Some("ACT_UNDISLIKE"));
        assert_eq!(find_comment_action_token(&page, "UgxParent.Child1", "like").as_deref(), Some("CHILD_LIKE"));
        assert_eq!(find_comment_action_token(&page, "UgxParent.Child1", "unlike").as_deref(), Some("CHILD_UNLIKE"));
        assert_eq!(find_comment_action_token(&page, "UgxParent.Child1", "dislike").as_deref(), Some("CHILD_DISLIKE"));
        assert_eq!(find_comment_action_token(&page, "UgxParent.Child1", "undislike").as_deref(), Some("CHILD_UNDISLIKE"));
    }
}
