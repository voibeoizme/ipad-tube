//! Trò chuyện trực tiếp (live chat) của video đang phát trực tiếp, chỉ đọc —
//! giống Stream Tube (src/api/innertube.rs: live_chat). Không cần tài khoản.
//!
//! Lần đầu (`cont` rỗng) lấy mã từ trang xem (`next`), các lần sau gửi mã `next`
//! mà lần trước trả về, đợi `timeoutMs` giữa hai lần.

use crate::account::{auth_ios_call, best_thumb, find, signed_in, text};
use crate::web::call;
use crate::Core;
use anyhow::{anyhow, bail, Result};
use serde_json::{json, Value};
use std::sync::atomic::{AtomicU64, Ordering};

static CHAT_SEQ: AtomicU64 = AtomicU64::new(1);

async fn chat_call(core: &Core, endpoint: &str, body: Value, incognito: bool) -> Result<Value> {
    if !incognito && signed_in(core) {
        if let Ok(r) = auth_ios_call(core, endpoint, body.clone()).await {
            return Ok(r);
        }
    }
    call(core, endpoint, body).await
}

/// Mã bắt đầu của khung chat ("Tất cả tin nhắn"), hoặc lỗi nếu video không có chat.
async fn first_token(core: &Core, id: &str, incognito: bool) -> Result<String> {
    let r = chat_call(core, "next", json!({ "videoId": id }), incognito).await?;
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

/// {"messages": [...], "next": mã?, "wait": ms, "sendParams": mã?}
pub async fn fetch(core: &Core, id: &str, cont: &str, incognito: bool) -> Result<Value> {
    let token = if cont.is_empty() { first_token(core, id, incognito).await? } else { cont.to_string() };
    let r = chat_call(core, "live_chat/get_live_chat", json!({ "continuation": token }), incognito).await?;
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
    let send_params = find(&r, "sendLiveChatMessageEndpoint")
        .and_then(|e| e.get("params"))
        .and_then(Value::as_str)
        .map(str::to_string);
    Ok(json!({"messages": msgs, "next": next, "wait": wait.clamp(1000, 10000), "sendParams": send_params}))
}

pub async fn send(core: &Core, params: &str, text: &str) -> Result<Value> {
    let text = text.trim();
    if params.is_empty() || text.is_empty() {
        bail!("Thiếu nội dung hoặc không có quyền gửi tin nhắn");
    }
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let seq = CHAT_SEQ.fetch_add(1, Ordering::Relaxed);
    let client_msg_id = format!("tubelite-{nanos}-{seq}");
    let body = json!({
        "params": params,
        "clientMessageId": client_msg_id,
        "richMessage": { "textSegments": [{ "text": text }] }
    });
    auth_ios_call(core, "live_chat/send_message", body).await?;
    Ok(json!({ "ok": true }))
}
