//! Trò chuyện trực tiếp (live chat) của video đang phát trực tiếp, chỉ đọc —
//! giống Stream Tube (src/api/innertube.rs: live_chat). Không cần tài khoản.
//!
//! Lần đầu (`cont` rỗng) lấy mã từ trang xem (`next`), các lần sau gửi mã `next`
//! mà lần trước trả về, đợi `timeoutMs` giữa hai lần.

use crate::account::{best_thumb, find, text};
use crate::Core;
use anyhow::{anyhow, Result};
use serde_json::{json, Value};

const WEB_VERSION: &str = "2.20251120.01.00";

pub(crate) async fn call(core: &Core, endpoint: &str, mut body: Value) -> Result<Value> {
    body["context"] = json!({ "client": { "clientName": "WEB", "clientVersion": WEB_VERSION, "hl": "vi", "gl": "VN" } });
    let r = core
        .http
        .post(format!("https://www.youtube.com/youtubei/v1/{endpoint}?prettyPrint=false"))
        .header("X-YouTube-Client-Name", "1")
        .header("X-YouTube-Client-Version", WEB_VERSION)
        .header("Origin", "https://www.youtube.com")
        .header("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36")
        .timeout(std::time::Duration::from_secs(20))
        .json(&body)
        .send()
        .await?;
    Ok(r.json().await?)
}

/// Mã bắt đầu của khung chat ("Tất cả tin nhắn"), hoặc lỗi nếu video không có chat.
async fn first_token(core: &Core, id: &str) -> Result<String> {
    let r = call(core, "next", json!({ "videoId": id })).await?;
    let lc = find(&r, "liveChatRenderer").ok_or_else(|| anyhow!("Video này không có trò chuyện trực tiếp"))?;
    let t = lc
        .pointer("/continuations/0/reloadContinuationData/continuation")
        .and_then(Value::as_str)
        .ok_or_else(|| anyhow!("Không mở được trò chuyện"))?;
    // "Trò chuyện hàng đầu" và "Tất cả" chỉ khác một cờ trong mã
    Ok(t.replacen("ggEMCAQY", "ggEMCAEY", 1))
}

fn chat_text(msg: Option<&Value>) -> String {
    let Some(runs) = msg.and_then(|m| m.get("runs")).and_then(Value::as_array) else {
        return msg.map(text).unwrap_or_default();
    };
    let mut out = String::new();
    for r in runs {
        if let Some(t) = r.get("text").and_then(Value::as_str) {
            out.push_str(t);
        } else if let Some(e) = r.get("emoji") {
            let custom = e.get("isCustomEmoji").and_then(Value::as_bool).unwrap_or(false);
            let s = if custom { e.pointer("/shortcuts/0").and_then(Value::as_str) } else { e.get("emojiId").and_then(Value::as_str) };
            out.push_str(s.unwrap_or(""));
        }
    }
    out
}

fn message(item: &Value) -> Option<Value> {
    let (r, paid) = if let Some(r) = item.get("liveChatTextMessageRenderer") {
        (r, None)
    } else if let Some(r) = item.get("liveChatPaidMessageRenderer") {
        (r, r.get("purchaseAmountText").map(text))
    } else {
        return None;
    };
    let mut role = "viewer";
    for b in r.get("authorBadges").and_then(Value::as_array).into_iter().flatten() {
        let b = b.get("liveChatAuthorBadgeRenderer").unwrap_or(b);
        match b.pointer("/icon/iconType").and_then(Value::as_str) {
            Some("OWNER") => role = "owner",
            Some("MODERATOR") if role != "owner" => role = "moderator",
            None if b.get("customThumbnail").is_some() && role == "viewer" => role = "member",
            _ => {}
        }
    }
    Some(json!({
        "id": r.get("id").and_then(Value::as_str).unwrap_or_default(),
        "author": r.get("authorName").map(text).unwrap_or_default(),
        "avatar": r.get("authorPhoto").and_then(best_thumb),
        "text": chat_text(r.get("message")),
        "role": role,
        "paid": paid,
    }))
}

/// {"messages": [...], "next": mã?, "wait": ms}
pub async fn fetch(core: &Core, id: &str, cont: &str) -> Result<Value> {
    let token = if cont.is_empty() { first_token(core, id).await? } else { cont.to_string() };
    let r = call(core, "live_chat/get_live_chat", json!({ "continuation": token })).await?;
    let c = r.pointer("/continuationContents/liveChatContinuation").ok_or_else(|| anyhow!("Trò chuyện đã kết thúc"))?;
    let mut msgs = Vec::new();
    for a in c.get("actions").and_then(Value::as_array).into_iter().flatten() {
        if let Some(m) = a.pointer("/addChatItemAction/item").and_then(message) {
            msgs.push(m);
        }
    }
    let (mut next, mut wait) = (None, 5000);
    if let Some(n) = c.pointer("/continuations/0").and_then(Value::as_object).and_then(|o| o.values().next()) {
        next = n.get("continuation").and_then(Value::as_str).map(str::to_string);
        wait = n.get("timeoutMs").and_then(Value::as_u64).unwrap_or(5000);
    }
    Ok(json!({"messages": msgs, "next": next, "wait": wait.clamp(1000, 10000)}))
}

/// Video đề xuất từ trang xem (WEB `next`), đọc thẳng `lockupViewModel` để có đủ
/// kênh, lượt xem, thời gian đăng, thời lượng (rustypipe bỏ mất kênh khi tên kênh
/// không kèm link, và không đọc được kiểu lượt xem mới "12 N").
pub async fn related(core: &Core, id: &str) -> Result<Vec<Value>> {
    let r = call(core, "next", json!({ "videoId": id })).await?;
    let mut list = Vec::new();
    crate::account::find_all(&r, "lockupViewModel", &mut list);
    let mut out = Vec::new();
    for l in list {
        if l.get("contentType").and_then(Value::as_str) != Some("LOCKUP_CONTENT_TYPE_VIDEO") {
            continue;
        }
        let Some(vid) = l.get("contentId").and_then(Value::as_str) else { continue };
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
        let channel = rows.first().map(|r| r.join(" và "));
        let (views, date) = match rows.get(1) {
            Some(r) => (r.first().cloned(), r.get(1).cloned()),
            None => (None, None),
        };
        let mut badges = Vec::new();
        if let Some(img) = l.get("contentImage") {
            crate::account::find_all(img, "thumbnailBadgeViewModel", &mut badges);
        }
        let badge = badges.iter().filter_map(|b| b.get("text").and_then(Value::as_str)).next().unwrap_or("");
        let duration = parse_clock(badge);
        let live = badge.to_lowercase().contains("trực tiếp") || badge.to_lowercase().contains("live");
        let avatar = md
            .and_then(|m| crate::account::find(m, "avatarViewModel"))
            .and_then(|a| a.pointer("/image/sources/0/url"))
            .and_then(Value::as_str);
        // channelId (nếu có link)
        let channel_id = md
            .and_then(|m| crate::account::find(m, "browseEndpoint"))
            .and_then(|b| b.get("browseId"))
            .and_then(Value::as_str)
            .filter(|b| b.starts_with("UC"));
        // "12 N lượt xem" hoặc "12 N": giữ chữ, thêm "lượt xem" nếu thiếu
        let views = views.map(|v| if v.contains("xem") || v.contains("view") { v } else { format!("{v} lượt xem") });
        out.push(json!({
            "type": "video", "id": vid, "title": title, "channel": channel, "channelId": channel_id,
            "viewsText": views, "dateText": date, "duration": duration, "live": live, "avatar": avatar,
        }));
    }
    Ok(out)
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
    let mut parts = Vec::new();
    crate::account::find_all(&r, "metadataParts", &mut parts);
    for ps in parts {
        for p in ps.as_array().into_iter().flatten() {
            if let Some(t) = p.pointer("/text/content").and_then(Value::as_str) {
                if t.contains("đăng ký") || t.to_lowercase().contains("subscriber") {
                    if let Some(n) = parse_vi_count(t) {
                        return Ok(Some(n));
                    }
                }
            }
        }
    }
    Ok(None)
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

#[cfg(test)]
mod tests {
    use super::parse_vi_count;
    #[test]
    fn vi_counts() {
        assert_eq!(parse_vi_count("504 N người đăng ký"), Some(504_000));
        assert_eq!(parse_vi_count("1,23 Tr người đăng ký"), Some(1_230_000));
        assert_eq!(parse_vi_count("3.215 người đăng ký"), Some(3215));
    }
}

/// Ảnh kênh đã biết (không gọi mạng).
pub fn cached_avatar(id: &str) -> Option<String> {
    AVATARS.lock().unwrap().as_ref()?.get(id).cloned().flatten()
}

static AVATARS: std::sync::Mutex<Option<std::collections::HashMap<String, Option<String>>>> = std::sync::Mutex::new(None);

/// Ảnh đại diện của kênh (mã UC… hoặc @handle), nhớ lại sau lần đầu.
/// Giao diện TV không gửi ảnh kênh nên trang chủ phải tự hỏi.
pub async fn channel_avatar(core: &Core, id: &str) -> Result<Option<String>> {
    if let Some(a) = AVATARS.lock().unwrap().get_or_insert_with(Default::default).get(id) {
        return Ok(a.clone());
    }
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
    let url = r
        .pointer("/metadata/channelMetadataRenderer/avatar")
        .and_then(|a| best_thumb(a))
        .or_else(|| {
            find(&r, "pageHeaderViewModel")
                .and_then(|h| find(h, "avatarViewModel"))
                .and_then(|a| a.pointer("/image/sources"))
                .and_then(Value::as_array)
                .and_then(|s| s.iter().filter_map(|x| x.get("url").and_then(Value::as_str)).next())
                .map(str::to_string)
        })
        .map(|u| if u.starts_with("//") { format!("https:{u}") } else { u })
        .map(|u| small_avatar(&u));
    let mut m = AVATARS.lock().unwrap();
    let m = m.get_or_insert_with(Default::default);
    if m.len() > 2000 {
        m.clear();
    }
    m.insert(id.to_string(), url.clone());
    Ok(url)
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
