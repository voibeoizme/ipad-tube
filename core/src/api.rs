//! Các hàm mà giao diện Swift gọi qua `tube_call(method, args_json)`.

use crate::{account, downloads, dash, services, subs_io, Core};
use anyhow::{anyhow, bail, Result};
use futures::StreamExt;
use rustypipe::model::paginator::Paginator;
use rustypipe::model::richtext::ToPlaintext;
use rustypipe::model::{
    AudioCodec, AudioFormat, ChannelTag, Comment, Thumbnail, UrlTarget, VideoCodec, VideoFormat, VideoItem, VideoPlayer,
    YouTubeItem,
};
use rustypipe::param::search_filter::{Feature, ItemType, Length, Order, SearchFilter, UploadDate};
use rustypipe::param::ChannelVideoTab;
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use std::sync::Arc;

/// Danh sách "tải thêm" đang mở.
#[derive(Clone)]
pub enum Pager {
    Videos(Paginator<VideoItem>),
    Items(Paginator<YouTubeItem>),
    Comments(Paginator<Comment>),
    /// Mã "trang tiếp" của API client TV (dữ liệu tài khoản).
    Tv(String),
    /// Mã "trang tiếp" của tab Video / Trực tiếp trên trang kênh (client WEB).
    WebChannel {
        token: String,
        channel: String,
        channel_id: String,
        avatar: Option<String>,
    },
}

impl Pager {
    fn exhausted(&self) -> bool {
        match self {
            Pager::Videos(p) => p.is_exhausted(),
            Pager::Items(p) => p.is_exhausted(),
            Pager::Comments(p) => p.is_exhausted(),
            Pager::Tv(t) => t.is_empty(),
            Pager::WebChannel { token, .. } => token.is_empty(),
        }
    }
}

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

fn arg_list(a: &Value, k: &str) -> Vec<String> {
    a[k].as_array().map(|x| x.iter().filter_map(|v| v.as_str().map(String::from)).collect()).unwrap_or_default()
}

pub async fn dispatch(core: &Arc<Core>, method: &str, a: &Value) -> Result<Value> {
    match method {
        "search" => search(core, a).await,
        "suggest" => {
            let q = arg_str(a, "q");
            if q.is_empty() {
                return Ok(json!([]));
            }
            Ok(json!(core.rp.query().search_suggestion(q).await.unwrap_or_default()))
        }
        "more" => more(core, a["pager"].as_u64().unwrap_or(0)).await,
        "channel" => channel(core, arg_str(a, "id"), arg_str(a, "tab")).await,
        "feed" => feed(core, arg_list(a, "ids")).await,
        "foryou" => for_you(core, a).await,
        "playlist" => playlist(core, arg_str(a, "id")).await,
        "video" => video(core, arg_str(a, "id")).await,
        "play" => {
            let q = a["q"].as_u64().unwrap_or(720) as u32;
            play(
                core,
                arg_str(a, "id"),
                q,
                arg_str(a, "mode"),
                a["refresh"].as_bool().unwrap_or(false),
                a["audio"].as_bool().unwrap_or(false),
                a["incognito"].as_bool().unwrap_or(false),
            )
            .await
        }
        "sponsor" => services::sponsor_segments(core, arg_str(a, "id"), &arg_list(a, "categories")).await,
        "sponsor_viewed" => services::sponsor_viewed(core, arg_str(a, "uuid")).await,
        "sb_categories" => Ok(services::categories()),
        "votes" => services::votes(core, arg_str(a, "id")).await,
        "branding" => services::branding(core, arg_list(a, "ids")).await,
        "import" => {
            let subs = subs_io::parse(a["text"].as_str().unwrap_or(""))?;
            Ok(json!(subs.iter().map(|(id, name)| json!({"id": id, "name": name})).collect::<Vec<_>>()))
        }
        "export" => {
            let subs: Vec<(String, String)> = a["subs"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|s| Some((s["id"].as_str()?.to_string(), s["name"].as_str().unwrap_or("").to_string())))
                .collect();
            let (text, ext) = subs_io::export(&subs, arg_str(a, "format"))?;
            Ok(json!({"text": text, "ext": ext}))
        }
        "auth_status" => account::status(core).await,
        "auth_start" => account::start(core).await,
        "auth_poll" => account::poll(core).await,
        "auth_logout" => account::logout(core).await,
        "my_feed" => account::feed(core, arg_str(a, "which")).await,
        "my_channels" => account::channels(core).await,
        "watch_start" => account::watch_start(core, arg_str(a, "id"), a["pos"].as_f64().unwrap_or(0.0), a["len"].as_f64().unwrap_or(0.0)).await,
        "watch_progress" => account::watch_progress(
            core,
            arg_str(a, "id"),
            a["pos"].as_f64().unwrap_or(0.0),
            a["playing"].as_bool().unwrap_or(true),
            a["stop"].as_bool().unwrap_or(false),
        )
        .await,
        "my_playlists" => account::playlists(core).await,
        "my_playlist" => account::playlist(core, arg_str(a, "id")).await,
        "like" => account::like(core, arg_str(a, "id"), arg_str(a, "kind")).await,
        "later_edit" => account::later_edit(core, arg_str(a, "id"), a["add"].as_bool().unwrap_or(true)).await,
        "playlist_edit" => account::playlist_edit(core, arg_str(a, "playlistId"), arg_str(a, "id"), a["add"].as_bool().unwrap_or(true)).await,
        "playlist_create" => account::playlist_create(core, arg_str(a, "title"), arg_str(a, "privacy"), arg_str(a, "id")).await,
        "not_interested" => account::not_interested(core, arg_str(a, "token")).await,
        "comment_post" => account::comment_post(core, arg_str(a, "id"), arg_str(a, "text")).await,
        "comment_reply" => account::comment_reply(core, arg_str(a, "videoId"), arg_str(a, "commentId"), arg_str(a, "text")).await,
        "comment_action" => account::comment_action(core, arg_str(a, "videoId"), arg_str(a, "parentId"), arg_str(a, "commentId"), arg_str(a, "kind")).await,
        "subscribe" => account::subscribe(core, arg_str(a, "id"), a["on"].as_bool().unwrap_or(true)).await,
        "download" => {
            let q = a["q"].as_u64().unwrap_or(720) as u32;
            downloads::start(core, arg_str(a, "id"), q, a["audio"].as_bool().unwrap_or(false), arg_str(a, "dir")).await
        }
        "download_status" => Ok(downloads::status(core)),
        "download_cancel" => Ok(downloads::cancel(core, arg_str(a, "id"))),
        "transcript" => downloads::transcript(core, arg_str(a, "id"), arg_str(a, "format")).await,
        "player_extras" => crate::web::player_extras(core, arg_str(a, "id")).await,
        "live_chat" => crate::livechat::fetch(core, arg_str(a, "id"), arg_str(a, "cont"), a["incognito"].as_bool().unwrap_or(false)).await,
        "live_chat_send" => crate::livechat::send(core, arg_str(a, "params"), arg_str(a, "text")).await,
        "logs" => Ok(json!(crate::log_text())),
        "log" => {
            crate::log(format!("[app] {}", arg_str(a, "text")));
            Ok(Value::Null)
        }
        "drop_pager" => {
            if let Some(id) = a["pager"].as_u64() {
                core.pagers.lock().unwrap().remove(&id);
            }
            Ok(Value::Null)
        }
        "clear_cache" => {
            let keep = arg_str(a, "keep");
            {
                let mut p = core.players.lock().await;
                if keep.is_empty() {
                    p.clear();
                } else {
                    p.retain(|k, _| k == keep);
                }
            }
            {
                let mut d = core.dash_index.lock().await;
                if keep.is_empty() {
                    d.clear();
                } else {
                    let prefix = format!("{keep}/");
                    d.retain(|k, _| k.starts_with(&prefix));
                }
            }
            core.playlists.lock().unwrap().clear();
            core.player_locks.lock().unwrap().retain(|k, v| k == keep || Arc::strong_count(v) > 1);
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
        "type": "video",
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

fn item_json(it: &YouTubeItem) -> Option<Value> {
    Some(match it {
        YouTubeItem::Video(v) => {
            if v.is_upcoming {
                return None;
            }
            video_json(v)
        }
        YouTubeItem::Channel(c) => json!({
            "type": "channel",
            "id": c.id,
            "title": c.name,
            "handle": c.handle,
            "avatar": best_thumb(&c.avatar, 176),
            "subscribers": c.subscriber_count,
            "description": c.short_description,
        }),
        YouTubeItem::Playlist(p) => json!({
            "type": "playlist",
            "id": p.id,
            "title": p.name,
            "thumb": best_thumb(&p.thumbnail, 480),
            "channel": p.channel.as_ref().map(|c| c.name.clone()),
            "channelId": p.channel.as_ref().map(|c| c.id.clone()),
            "count": p.video_count,
        }),
    })
}

fn items_json(items: &[VideoItem]) -> Vec<Value> {
    items.iter().filter(|v| !v.is_upcoming).map(video_json).collect()
}

fn comment_json(core: &Core, c: &Comment) -> Value {
    json!({
        "id": c.id,
        "text": c.text.to_plaintext(),
        "author": c.author.as_ref().map(|a| a.name.clone()),
        "authorId": c.author.as_ref().map(|a| a.id.clone()),
        "avatar": c.author.as_ref().and_then(|a| best_thumb(&a.avatar, 88)),
        "date": c.publish_date_txt,
        "likes": c.like_count,
        "replyCount": c.reply_count,
        "byOwner": c.by_owner,
        "pinned": c.pinned,
        "hearted": c.hearted,
        "replies": if c.reply_count > 0 { store_pager(core, Pager::Comments(c.replies.clone())) } else { None },
    })
}

pub fn store_pager(core: &Core, p: Pager) -> Option<u64> {
    if p.exhausted() {
        return None;
    }
    let id = core.new_id();
    let mut map = core.pagers.lock().unwrap();
    if map.len() > 200 {
        let mut keys: Vec<u64> = map.keys().copied().collect();
        keys.sort_unstable();
        for k in keys.iter().take(map.len() - 150) {
            map.remove(k);
        }
    }
    map.insert(id, p);
    Some(id)
}

async fn more(core: &Arc<Core>, id: u64) -> Result<Value> {
    let p = core.pagers.lock().unwrap().get(&id).cloned();
    let Some(p) = p else { return Ok(json!({"items": [], "pager": null})) };
    let q = core.rp.query();
    let (items, next): (Vec<Value>, Option<Pager>) = match p {
        Pager::Videos(p) => match p.next(&q).await? {
            Some(n) => (items_json(&n.items), Some(Pager::Videos(n))),
            None => (vec![], None),
        },
        Pager::Items(p) => match p.next(&q).await? {
            Some(n) => (n.items.iter().filter_map(item_json).collect(), Some(Pager::Items(n))),
            None => (vec![], None),
        },
        Pager::Comments(p) => match p.next(&q).await? {
            Some(n) => (n.items.iter().map(|c| comment_json(core, c)).collect(), Some(Pager::Comments(n))),
            None => (vec![], None),
        },
        Pager::Tv(t) => {
            let (items, next) = crate::account::more(core, &t).await?;
            (items, next.filter(|n| *n != t).map(Pager::Tv))
        }
        Pager::WebChannel { token, channel, channel_id, avatar } => {
            let (items, next) = crate::web::channel_more(core, &token, &channel, &channel_id, avatar.as_deref()).await?;
            let pager = next
                .filter(|n| *n != token)
                .map(|n| Pager::WebChannel { token: n, channel, channel_id, avatar });
            (items, pager)
        }
    };
    let mut map = core.pagers.lock().unwrap();
    let keep = matches!(&next, Some(n) if !n.exhausted()) && !items.is_empty();
    if keep {
        map.insert(id, next.unwrap());
    } else {
        map.remove(&id);
    }
    Ok(json!({"items": items, "pager": if keep { Some(id) } else { None }}))
}

// ---------- Tìm kiếm ----------

fn looks_like_link(q: &str) -> bool {
    let l = q.to_lowercase();
    l.contains("youtu.be/") || l.contains("youtube.com/") || (l.starts_with('@') && !l.contains(' '))
}

fn build_filter(a: &Value) -> SearchFilter {
    let mut f = SearchFilter::new();
    f = f.sort_opt(match arg_str(a, "sort") {
        "date" => Some(Order::Date),
        "views" => Some(Order::Views),
        "rating" => Some(Order::Rating),
        _ => None,
    });
    f = f.date_opt(match arg_str(a, "date") {
        "hour" => Some(UploadDate::Hour),
        "day" => Some(UploadDate::Day),
        "week" => Some(UploadDate::Week),
        "month" => Some(UploadDate::Month),
        "year" => Some(UploadDate::Year),
        _ => None,
    });
    f = f.length_opt(match arg_str(a, "length") {
        "short" => Some(Length::Short),
        "medium" => Some(Length::Medium),
        "long" => Some(Length::Long),
        _ => None,
    });
    f = f.item_type_opt(match arg_str(a, "type") {
        "video" => Some(ItemType::Video),
        "channel" => Some(ItemType::Channel),
        "playlist" => Some(ItemType::Playlist),
        _ => None,
    });
    if a["live"].as_bool() == Some(true) {
        f = f.feature(Feature::IsLive);
    }
    if a["subtitles"].as_bool() == Some(true) {
        f = f.feature(Feature::Subtitles);
    }
    f
}

async fn search(core: &Arc<Core>, a: &Value) -> Result<Value> {
    let q = arg_str(a, "q");
    if q.is_empty() {
        bail!("Hãy nhập từ khoá");
    }
    if looks_like_link(q) {
        match core.rp.query().resolve_string(q, false).await {
            Ok(UrlTarget::Video { id, start_time }) => {
                return Ok(json!({"target": {"type": "video", "id": id, "t": start_time}}))
            }
            Ok(UrlTarget::Channel { id }) => return Ok(json!({"target": {"type": "channel", "id": id}})),
            Ok(UrlTarget::Playlist { id }) => return Ok(json!({"target": {"type": "playlist", "id": id}})),
            _ => {}
        }
    }
    let filter = build_filter(a);
    let r = core.rp.query().search_filter::<YouTubeItem, _>(q, &filter).await?;
    let items: Vec<Value> = r.items.items.iter().filter_map(item_json).collect();
    Ok(json!({
        "items": items,
        "pager": store_pager(core, Pager::Items(r.items)),
        "corrected": r.corrected_query,
    }))
}

// ---------- Kênh, playlist, bảng tin ----------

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

async fn channel(core: &Arc<Core>, id: &str, tab: &str) -> Result<Value> {
    let id = resolve_channel(core, id).await?;
    let q = core.rp.query();
    if tab != "playlists" && tab != "shorts" {
        match crate::web::channel_tab(core, &id, tab).await {
            Ok((mut res, next_tok)) => {
                let channel = res["name"].as_str().unwrap_or_default().to_string();
                let avatar = res["avatar"].as_str().map(str::to_string);
                res["pager"] = json!(next_tok.and_then(|token| {
                    store_pager(core, Pager::WebChannel { token, channel, channel_id: id.clone(), avatar })
                }));
                return Ok(res);
            }
            Err(e) => crate::tlog!("[kênh] web channel_tab lỗi ({e:#}), dùng rustypipe"),
        }
    }
    if tab == "playlists" {
        let c = q.channel_playlists(&id).await?;
        let items: Vec<Value> = c
            .content
            .items
            .iter()
            .map(|p| {
                json!({"type": "playlist", "id": p.id, "title": p.name, "thumb": best_thumb(&p.thumbnail, 480),
                       "channel": c.name, "channelId": c.id, "count": p.video_count})
            })
            .collect();
        // Paginator<PlaylistItem> không gộp được vào Pager; chỉ trả trang đầu.
        return Ok(json!({"id": c.id, "name": c.name, "items": items, "pager": null,
                         "avatar": best_thumb(&c.avatar, 176), "subscribers": c.subscriber_count}));
    }
    let t = match tab {
        "shorts" => ChannelVideoTab::Shorts,
        "live" => ChannelVideoTab::Live,
        _ => ChannelVideoTab::Videos,
    };
    let c = q.channel_videos_tab(&id, t).await?;
    let subs = match tokio::time::timeout(std::time::Duration::from_secs(6), crate::web::channel_subs(core, &c.id)).await {
        Ok(Ok(Some(n))) => Some(n),
        Ok(Err(e)) => {
            crate::tlog!("[kênh] không đọc được số người đăng ký: {e:#}");
            c.subscriber_count
        }
        _ => c.subscriber_count,
    };
    let mut items = items_json(&c.content.items);
    for it in items.iter_mut() {
        if it["channel"].is_null() {
            it["channel"] = json!(c.name);
            it["channelId"] = json!(c.id);
        }
        if tab == "shorts" {
            it["short"] = json!(true);
        }
    }
    Ok(json!({
        "id": c.id,
        "name": c.name,
        "handle": c.handle,
        "subscribers": subs,
        "videoCount": c.video_count,
        "avatar": best_thumb(&c.avatar, 176),
        "banner": best_thumb(&c.banner, 1280),
        "description": c.description,
        "hasShorts": c.has_shorts,
        "hasLive": c.has_live,
        "items": items,
        "pager": store_pager(core, Pager::Videos(c.content)),
    }))
}

async fn playlist(core: &Arc<Core>, id: &str) -> Result<Value> {
    if id.is_empty() {
        bail!("Thiếu mã playlist");
    }
    let p = core.rp.query().playlist(id).await?;
    Ok(json!({
        "id": p.id,
        "name": p.name,
        "count": p.video_count,
        "channel": p.channel.as_ref().map(|c| c.name.clone()),
        "channelId": p.channel.as_ref().map(|c| c.id.clone()),
        "description": p.description.as_ref().map(|d| d.to_plaintext()),
        "updated": p.last_update_txt,
        "items": items_json(&p.videos.items),
        "pager": store_pager(core, Pager::Videos(p.videos)),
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
                    "type": "video",
                    "id": v.id,
                    "title": v.name,
                    "views": v.view_count,
                    "date": v.publish_date.unix_timestamp(),
                    "channel": rss.name,
                    "channelId": rss.id,
                    "avatar": crate::web::cached_avatar(&core, &rss.id),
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

async fn feed_items(core: &Arc<Core>, ids: Vec<String>) -> (Vec<Value>, Vec<String>) {
    let results: Vec<_> = futures::stream::iter(ids.into_iter().map(|id| channel_latest(core.clone(), id)))
        .buffer_unordered(12)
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
    let mut seen = HashSet::new();
    items.retain(|v| v["id"].as_str().is_some_and(|id| !id.is_empty() && seen.insert(id.to_string())));
    (items, failed)
}

async fn feed(core: &Arc<Core>, ids: Vec<String>) -> Result<Value> {
    let (mut items, failed) = feed_items(core, ids).await;
    items.truncate(200);
    Ok(json!({"items": items, "failed": failed}))
}

/// Trộn nhiều danh sách lần lượt từng mục một, bỏ trùng.
fn interleave(lists: Vec<Vec<Value>>, exclude: &HashSet<String>, limit: usize) -> Vec<Value> {
    let mut seen: HashSet<String> = exclude.clone();
    let mut out = Vec::new();
    let mut iters: Vec<_> = lists.into_iter().map(|l| l.into_iter()).collect();
    loop {
        let mut any = false;
        for it in iters.iter_mut() {
            if let Some(v) = it.next() {
                any = true;
                let id = v["id"].as_str().unwrap_or("").to_string();
                if !id.is_empty() && seen.insert(id) {
                    out.push(v);
                }
            }
        }
        if !any || out.len() >= limit {
            break;
        }
    }
    out.truncate(limit);
    out
}

fn channel_key(v: &Value) -> String {
    v["channelId"].as_str().filter(|s| !s.is_empty()).or_else(|| v["channel"].as_str()).unwrap_or("").to_string()
}

/// Mỗi kênh tối đa `n` video (Stream Tube 1.0.5, #309: một kênh chiếm hết "Dành cho bạn").
fn cap_per_channel(items: Vec<Value>, n: usize) -> Vec<Value> {
    let mut count: HashMap<String, usize> = HashMap::new();
    items
        .into_iter()
        .filter(|v| {
            let k = channel_key(v);
            if k.is_empty() {
                return true;
            }
            let c = count.entry(k).or_default();
            *c += 1;
            *c <= n
        })
        .collect()
}

/// Giữ thứ tự, nhưng hoãn video của kênh đã có 2 trong 8 video gần nhất để một kênh
/// đăng nhiều không phủ kín màn hình. Không bỏ video nào.
pub fn spread_by_channel(items: Vec<Value>) -> Vec<Value> {
    const WINDOW: usize = 8;
    const MAX_IN_WINDOW: usize = 2;
    let mut pending: std::collections::VecDeque<Value> = items.into();
    let mut out: Vec<Value> = Vec::with_capacity(pending.len());
    while !pending.is_empty() {
        let recent: Vec<String> = out.iter().rev().take(WINDOW).map(channel_key).collect();
        let fits = pending.iter().position(|v| {
            let k = channel_key(v);
            k.is_empty() || recent.iter().filter(|r| **r == k).count() < MAX_IN_WINDOW
        });
        let v = match fits {
            Some(i) => pending.remove(i).unwrap(),
            None => pending.pop_front().unwrap(),
        };
        out.push(v);
    }
    out
}

/// "Dành cho bạn": video liên quan tới những gì đã xem/tìm, trộn với video mới của kênh theo dõi.
async fn for_you(core: &Arc<Core>, a: &Value) -> Result<Value> {
    let seeds: Vec<String> = arg_list(a, "seeds").into_iter().take(6).collect();
    let queries: Vec<String> = arg_list(a, "queries").into_iter().take(2).collect();
    let subs = arg_list(a, "subs");
    let exclude: HashSet<String> = arg_list(a, "exclude").into_iter().collect();

    let related = futures::stream::iter(seeds.into_iter().map(|id| {
        let core = core.clone();
        async move {
            match core.rp.query().video_details(&id).await {
                Ok(d) => items_json(&d.recommended.items).into_iter().filter(|v| v["short"] != json!(true)).take(10).collect(),
                Err(_) => Vec::new(),
            }
        }
    }))
    .buffer_unordered(4)
    .collect::<Vec<Vec<Value>>>();
    let searches = futures::stream::iter(queries.into_iter().map(|q| {
        let core = core.clone();
        async move {
            match core.rp.query().search::<VideoItem, _>(&q).await {
                Ok(r) => items_json(&r.items.items).into_iter().take(8).collect(),
                Err(_) => Vec::new(),
            }
        }
    }))
    .buffer_unordered(2)
    .collect::<Vec<Vec<Value>>>();
    let recent = async {
        if subs.is_empty() {
            return Vec::new();
        }
        let (items, _) = feed_items(core, subs).await;
        let cutoff = time::OffsetDateTime::now_utc().unix_timestamp() - 14 * 86400;
        items.into_iter().filter(|v| v["date"].as_i64().unwrap_or(0) >= cutoff).take(30).collect::<Vec<_>>()
    };
    let (related, searches, recent) = tokio::join!(related, searches, recent);
    let mut lists = related;
    lists.extend(searches);
    lists.push(recent);
    let items = spread_by_channel(cap_per_channel(interleave(lists, &exclude, 160), 4));
    let items: Vec<Value> = items.into_iter().take(120).collect();
    if items.is_empty() {
        // Chưa có gì để gợi ý: dùng video thịnh hành nếu YouTube còn trang này.
        if let Ok(t) = core.rp.query().trending().await {
            return Ok(json!({"items": items_json(&t)}));
        }
    }
    Ok(json!({"items": items}))
}

// ---------- Video ----------

async fn video(core: &Arc<Core>, id: &str) -> Result<Value> {
    if id.len() != 11 {
        bail!("Mã video không hợp lệ");
    }
    // Thư viện và trang xem chạy song song: nhanh hơn, và một bên hỏng thì bên kia bù.
    let web = async {
        match tokio::time::timeout(std::time::Duration::from_secs(15), crate::web::watch(core, id)).await {
            Ok(r) => r,
            Err(_) => Err(anyhow!("trang xem quá thời gian")),
        }
    };
    let q = core.rp.query();
    let (details, web) = tokio::join!(q.video_details(id), web);
    match details {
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
                "commentCount": d.top_comments.count,
            });
            let cj = channel_json(&d.channel);
            for (k, v) in cj.as_object().unwrap() {
                o[k] = v.clone();
            }
            match web {
                Ok(w) => merge_watch(&mut o, w),
                Err(e) => crate::tlog!("[trang xem] {e:#}"),
            }
            fill_related(core, &mut o, id).await;
            o["relatedPager"] = json!(store_pager(core, Pager::Videos(d.recommended)));
            o["topComments"] = json!(store_pager(core, Pager::Comments(d.top_comments)));
            o["latestComments"] = json!(store_pager(core, Pager::Comments(d.latest_comments)));
            Ok(o)
        }
        Err(e) => {
            crate::tlog!("[video] thư viện không đọc được {id}: {e}");
            // Dự phòng: lấy thông tin cơ bản từ player, phần còn lại từ trang xem.
            let p = player(core, id, false).await.map_err(|_| anyhow!(e))?;
            let d = &p.details;
            let mut o = json!({
                "id": d.id,
                "title": d.name,
                "description": d.description,
                "views": d.view_count,
                "duration": d.duration,
                "channel": d.channel_name,
                "channelId": d.channel_id,
                "live": d.is_live,
                "related": [],
            });
            match web {
                Ok(w) => merge_watch(&mut o, w),
                Err(e) => crate::tlog!("[trang xem] {e:#}"),
            }
            fill_related(core, &mut o, id).await;
            Ok(o)
        }
    }
}

/// YouTube không gửi đề xuất (hay gặp ở video trực tiếp đã phát): dùng video mới của
/// kênh để vẫn có Video tiếp theo (Stream Tube 1.0.5, #350).
async fn fill_related(core: &Arc<Core>, o: &mut Value, id: &str) {
    if o["related"].as_array().is_some_and(|a| !a.is_empty()) {
        return;
    }
    let Some(ch) = o["channelId"].as_str().filter(|c| c.starts_with("UC")).map(str::to_string) else { return };
    if let Ok(c) = core.rp.query().channel_videos(&ch).await {
        let list: Vec<Value> = items_json(&c.content.items)
            .into_iter()
            .filter(|v| v["id"].as_str() != Some(id))
            .map(|mut v| {
                if v["channel"].is_null() {
                    v["channel"] = json!(c.name);
                    v["channelId"] = json!(c.id);
                }
                v
            })
            .collect();
        o["related"] = json!(list);
    }
}

/// Bù phần thiếu bằng dữ liệu trang xem: đề xuất có đủ kênh / lượt xem / thời gian,
/// ảnh và số người đăng ký của kênh (thư viện hay đọc sai hoặc bỏ trống).
fn merge_watch(o: &mut Value, w: crate::web::Watch) {
    if !w.related.is_empty() {
        o["related"] = json!(w.related);
    }
    if let Some(m) = w.owner.as_object() {
        for (k, v) in m {
            let replace = match k.as_str() {
                // số người đăng ký: trang xem đọc đúng hơn
                "subscribers" => true,
                _ => o[k].is_null() || o[k] == "",
            };
            if replace {
                o[k] = v.clone();
            }
        }
    }
}

/// Lấy (và giữ tạm) thông tin luồng phát của video.
pub async fn player(core: &Arc<Core>, id: &str, refresh: bool) -> Result<Arc<VideoPlayer>> {
    player_with(core, id, refresh, false).await
}

pub async fn player_with(core: &Arc<Core>, id: &str, refresh: bool, incognito: bool) -> Result<Arc<VideoPlayer>> {
    let now = time::OffsetDateTime::now_utc();
    if let Some((p, at)) = core.players.lock().await.get(id) {
        // Vừa lấy lại cách đây vài giây (một yêu cầu khác đã làm mới): dùng luôn.
        let fresh = at.elapsed() < std::time::Duration::from_secs(20);
        if (!refresh || fresh) && p.valid_until > now + time::Duration::minutes(10) {
            return Ok(p.clone());
        }
    }
    // Chỉ một yêu cầu lấy thông tin luồng cho mỗi video cùng lúc.
    let lock = {
        let mut m = core.player_locks.lock().unwrap();
        m.entry(id.to_string()).or_default().clone()
    };
    let _g = lock.lock().await;
    if let Some((p, at)) = core.players.lock().await.get(id) {
        if at.elapsed() < std::time::Duration::from_secs(20) && p.valid_until > now + time::Duration::minutes(10) {
            return Ok(p.clone());
        }
    }
    let p = Arc::new(fetch_player(core, id, incognito).await?);
    let mut map = core.players.lock().await;
    map.retain(|_, v| v.0.valid_until > now);
    map.insert(id.to_string(), (p.clone(), std::time::Instant::now()));
    drop(map);
    core.dash_index.lock().await.retain(|k, _| !k.starts_with(id));
    Ok(p)
}

/// Giống Stream Tube: client ẩn danh (iOS, có HLS sẵn) trước. Nếu bị chặn và đã đăng
/// nhập (không ở chế độ Ẩn danh) thì dùng client TV bằng tài khoản; cuối cùng là thứ tự mặc định của rustypipe.
async fn fetch_player(core: &Arc<Core>, id: &str, incognito: bool) -> Result<VideoPlayer> {
    use rustypipe::client::ClientType;
    let q = core.rp.query();
    let first = match q.player_from_clients(id, &[ClientType::Ios]).await {
        Ok(p) => return Ok(p),
        Err(e) => e,
    };
    crate::tlog!("[tubecore] client iOS lỗi: {first}");
    if !incognito && account::signed_in(core) {
        match q.clone().authenticated().player_from_clients(id, &[ClientType::Tv]).await {
            Ok(p) => return Ok(p),
            Err(e) => crate::tlog!("[tubecore] client TV (tài khoản) lỗi: {e}"),
        }
    }
    Ok(q.player(id).await?)
}

/// Thông tin luồng vừa lấy chưa lâu (link mới của client TV có thể bị từ chối vài giây đầu).
pub async fn player_age(core: &Core, id: &str) -> std::time::Duration {
    core.players.lock().await.get(id).map(|(_, at)| at.elapsed()).unwrap_or_default()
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

/// Luồng tiếng AAC tốt nhất (bản gốc nếu video có nhiều bản lồng tiếng).
pub fn best_audio(p: &VideoPlayer) -> Option<u32> {
    let ok = |a: &&rustypipe::model::AudioStream| a.codec == AudioCodec::Mp4a && a.format == AudioFormat::M4a;
    p.audio_streams
        .iter()
        .filter(|a| ok(a) && a.track.as_ref().is_none_or(|t| t.is_default))
        .max_by_key(|a| a.bitrate)
        .or_else(|| p.audio_streams.iter().filter(ok).max_by_key(|a| a.bitrate))
        .map(|a| a.itag)
}

async fn play(core: &Arc<Core>, id: &str, q: u32, mode: &str, refresh: bool, audio: bool, incognito: bool) -> Result<Value> {
    if id.len() != 11 {
        bail!("Mã video không hợp lệ");
    }
    // Như Stream Tube: HLS của client visionOS (iOS dự phòng) là đường phát chính.
    let hls = crate::hlsclient::manifest(core, id, refresh).await;
    if let Err(e) = &hls {
        crate::tlog!("[play] không lấy được HLS: {e:#}");
    }
    let p = match player_with(core, id, refresh, incognito).await {
        Ok(p) => p,
        Err(e) => {
            let Ok(m) = hls else { return Err(e) };
            crate::tlog!("[play] rustypipe lỗi ({e:#}), chỉ phát HLS");
            return Ok(json!({
                "sources": [
                    {"kind": "hls", "url": core.local(&format!("/hls/{id}/master.m3u8?q={q}"))},
                    {"kind": "direct", "url": m.url},
                ],
                "qualities": [144, 240, 360, 480, 720, 1080],
                "duration": 0, "live": m.live, "client": m.client, "subtitles": [],
            }));
        }
    };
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

    let mut sources = Vec::new();
    let live = p.details.is_live;
    if audio && !live {
        if let Some(itag) = best_audio(&p) {
            sources.push(json!({"kind": "audio", "url": core.local(&format!("/raw/{id}/{itag}"))}));
            sources.push(json!({"kind": "audio-hls", "url": core.local(&format!("/dash/{id}/{itag}/index.m3u8"))}));
        }
    }
    let mut src: Vec<(&str, Value)> = Vec::new();
    if hls.is_ok() || p.hls_manifest_url.is_some() {
        src.push(("hls", json!({"kind": "hls", "url": core.local(&format!("/hls/{id}/master.m3u8?q={q}"))})));
    }
    if dash::pick(&p, q).is_some() {
        src.push(("dash", json!({"kind": "dash", "url": core.local(&format!("/dash/{id}/master.m3u8?q={q}"))})));
    }
    if let Some(itag) = progressive(&p, q) {
        src.push(("mp4", json!({"kind": "mp4", "url": core.local(&format!("/raw/{id}/{itag}"))})));
    }
    if let Some(h) = hls.as_ref().ok().map(|m| m.url.clone()).or_else(|| p.hls_manifest_url.clone()) {
        src.push(("direct", json!({"kind": "direct", "url": h})));
    }
    // Luồng tách (dash/mp4) của client iOS bị YouTube chặn ở các đoạn sau (cần PO token),
    // nên luôn thử HLS trước, bất kể cách phát đã chọn.
    let order: &[&str] = match mode {
        "dash" => &["hls", "dash", "direct", "mp4"],
        "mp4" => &["hls", "mp4", "direct", "dash"],
        "direct" => &["direct", "hls", "dash", "mp4"],
        _ => &["hls", "direct", "dash", "mp4"],
    };
    for k in order {
        if let Some((_, v)) = src.iter().find(|(kk, _)| kk == k) {
            sources.push(v.clone());
        }
    }
    if sources.is_empty() {
        bail!("Không tìm thấy luồng H.264 mà iPad phát được cho video này");
    }
    Ok(json!({
        "sources": sources,
        "qualities": qualities,
        "duration": p.details.duration,
        "live": live,
        "client": hls.as_ref().map(|m| m.client.to_string()).unwrap_or_else(|_| format!("{:?}", p.client_type)),
        "subtitles": p.subtitles.iter().map(|s| json!({"lang": s.lang, "name": s.lang_name, "auto": s.auto_generated})).collect::<Vec<_>>(),
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn spreads_one_channel() {
        let v = |id: &str, c: &str| json!({"id": id, "channelId": c});
        let items = vec![v("1", "A"), v("2", "A"), v("3", "A"), v("4", "A"), v("5", "B"), v("6", "C")];
        let out: Vec<String> = spread_by_channel(items).iter().map(|x| x["id"].as_str().unwrap().to_string()).collect();
        assert_eq!(out, ["1", "2", "5", "6", "3", "4"]);
        let capped = cap_per_channel(vec![v("1", "A"), v("2", "A"), v("3", "A")], 2);
        assert_eq!(capped.len(), 2);
    }

    #[test]
    fn interleave_dedupes() {
        let a = vec![json!({"id":"a"}), json!({"id":"b"})];
        let b = vec![json!({"id":"b"}), json!({"id":"c"}), json!({"id":"d"})];
        let ex: HashSet<String> = ["d".to_string()].into_iter().collect();
        let out = interleave(vec![a, b], &ex, 10);
        let ids: Vec<&str> = out.iter().map(|v| v["id"].as_str().unwrap()).collect();
        assert_eq!(ids, vec!["a", "b", "c"]);
    }
}
