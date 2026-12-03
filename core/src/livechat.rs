//! Trò chuyện trực tiếp (live chat) của video đang phát trực tiếp, chỉ đọc —
//! giống Stream Tube (src/api/innertube.rs: live_chat). Không cần tài khoản.
//!
//! Lần đầu (`cont` rỗng) lấy mã từ trang xem (`next`), các lần sau gửi mã `next`
//! mà lần trước trả về, đợi `timeoutMs` giữa hai lần.

use crate::account::{best_thumb, find, text};
use crate::web::call;
use crate::Core;
use anyhow::{anyhow, Result};
use serde_json::{json, Value};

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
    } else {
        let r = item.get("liveChatPaidMessageRenderer")?;
        (r, r.get("purchaseAmountText").map(text))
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
