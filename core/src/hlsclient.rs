//! Lấy danh sách phát HLS giống hệt Stream Tube (src/api/streams.rs):
//! client visionOS trước (không cần PO token, không cần giải mã JS), rồi client iOS
//! với mã khách (visitor id) còn dùng được. Luồng tách (DASH) của các client này cần
//! PO token nên YouTube chặn (403) các đoạn phía sau: chỉ đường HLS là dùng được.

use crate::Core;
use anyhow::{anyhow, bail, Result};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::Mutex;
use std::time::{Duration, Instant};

const WEB_VERSION: &str = "2.20251120.01.00";

const VISION_VERSION: &str = "1.02";
pub const VISION_UA: &str =
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15";

pub const IOS_VERSION: &str = "20.10.4";
pub const IOS_UA: &str = "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)";

/// Danh sách phát HLS của một video và User-Agent dùng để tải nó.
#[derive(Clone, Debug)]
pub struct Manifest {
    pub url: String,
    pub ua: &'static str,
    pub client: &'static str,
    pub live: bool,
    at: Instant,
}

static CACHE: Mutex<Option<HashMap<String, Manifest>>> = Mutex::new(None);
static VISITOR: Mutex<Option<(String, Instant)>> = Mutex::new(None);
static IOS_VISITOR: Mutex<String> = Mutex::new(String::new());

/// Mã khách ẩn danh (giữ 6 giờ). Yêu cầu có mã này ít bị hỏi "xác nhận không phải bot".
async fn visitor_data(core: &Core) -> Option<String> {
    if let Some((v, t)) = VISITOR.lock().unwrap().clone() {
        if t.elapsed() < Duration::from_secs(6 * 3600) {
            return Some(v);
        }
    }
    let body = json!({ "context": { "client": { "clientName": "WEB", "clientVersion": WEB_VERSION, "hl": "en", "gl": "US" } } });
    let r: Value = core
        .http
        .post("https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false")
        .timeout(Duration::from_secs(15))
        .json(&body)
        .send()
        .await
        .ok()?
        .json()
        .await
        .ok()?;
    let v = r.pointer("/responseContext/visitorData")?.as_str()?.to_string();
    *VISITOR.lock().unwrap() = Some((v.clone(), Instant::now()));
    Some(v)
}

struct Client {
    label: &'static str,
    id: &'static str,
    version: &'static str,
    ua: &'static str,
    client: Value,
}

fn vision() -> Client {
    Client {
        label: "visionOS",
        id: "101",
        version: VISION_VERSION,
        ua: VISION_UA,
        client: json!({
            "clientName": "VISIONOS", "clientVersion": VISION_VERSION,
            "deviceMake": "Apple", "deviceModel": "RealityDevice17,1",
            "osName": "visionOS", "osVersion": "26.5.23O471",
        }),
    }
}

fn ios() -> Client {
    Client {
        label: "iOS",
        id: "5",
        version: IOS_VERSION,
        ua: IOS_UA,
        client: json!({
            "clientName": "IOS", "clientVersion": IOS_VERSION,
            "deviceMake": "Apple", "deviceModel": "iPhone16,2",
            "osName": "iPhone", "osVersion": "18.3.2.22D82",
        }),
    }
}

async fn call(core: &Core, id: &str, c: &Client, vd: &str) -> Result<Value> {
    let mut client = c.client.clone();
    client["userAgent"] = json!(c.ua);
    client["hl"] = json!("vi");
    client["gl"] = json!("VN");
    if !vd.is_empty() {
        client["visitorData"] = json!(vd);
    }
    let body = json!({ "videoId": id, "contentCheckOk": true, "racyCheckOk": true, "context": { "client": client } });
    let mut rq = core
        .http
        .post("https://www.youtube.com/youtubei/v1/player?prettyPrint=false")
        .timeout(Duration::from_secs(20))
        .header("User-Agent", c.ua)
        .header("X-YouTube-Client-Name", c.id)
        .header("X-YouTube-Client-Version", c.version)
        .header("Origin", "https://www.youtube.com");
    if !vd.is_empty() {
        rq = rq.header("X-Goog-Visitor-Id", vd);
    }
    let r: Value = rq.json(&body).send().await?.json().await?;
    let status = r.pointer("/playabilityStatus/status").and_then(Value::as_str).unwrap_or("");
    if status != "OK" && !status.is_empty() {
        let reason = r.pointer("/playabilityStatus/reason").and_then(Value::as_str).unwrap_or(status);
        bail!("{}: {reason}", c.label);
    }
    Ok(r)
}

fn hls_of(r: &Value) -> Option<String> {
    r.pointer("/streamingData/hlsManifestUrl").and_then(Value::as_str).map(str::to_string)
}

fn is_live(r: &Value) -> bool {
    r.pointer("/videoDetails/isLive").and_then(Value::as_bool).unwrap_or(false)
}

async fn from_vision(core: &Core, id: &str) -> Result<Manifest> {
    let c = vision();
    let vd = visitor_data(core).await.unwrap_or_default();
    let r = call(core, id, &c, &vd).await?;
    let url = hls_of(&r).ok_or_else(|| anyhow!("visionOS: không có HLS"))?;
    Ok(Manifest { url, ua: c.ua, client: c.label, live: is_live(&r), at: Instant::now() })
}

/// iOS: mã khách đang dùng được trước, rồi mã mới (mỗi yêu cầu không mã là một khách mới).
async fn from_ios(core: &Core, id: &str) -> Result<Manifest> {
    let c = ios();
    let mut last = anyhow!("iOS: không có HLS");
    for attempt in 0..5 {
        let kept = IOS_VISITOR.lock().unwrap().clone();
        let vd = if attempt % 2 == 0 { kept.clone() } else { String::new() };
        let r = call(core, id, &c, &vd).await?;
        if let Some(url) = hls_of(&r) {
            if vd.is_empty() {
                if let Some(v) = r.pointer("/responseContext/visitorData").and_then(Value::as_str) {
                    *IOS_VISITOR.lock().unwrap() = v.to_string();
                }
            }
            return Ok(Manifest { url, ua: c.ua, client: c.label, live: is_live(&r), at: Instant::now() });
        }
        if !kept.is_empty() && vd == kept && attempt >= 2 {
            IOS_VISITOR.lock().unwrap().clear();
        }
        last = anyhow!("iOS: không có HLS");
    }
    Err(last)
}

/// Danh sách phát HLS cho video (giữ 4 giờ). `refresh`: lấy lại (link cũ bị từ chối).
pub async fn manifest(core: &Core, id: &str, refresh: bool) -> Result<Manifest> {
    if let Some(m) = CACHE.lock().unwrap().get_or_insert_with(HashMap::new).get(id) {
        let fresh = m.at.elapsed() < Duration::from_secs(20);
        if (!refresh || fresh) && m.at.elapsed() < Duration::from_secs(4 * 3600) {
            return Ok(m.clone());
        }
    }
    let m = match from_vision(core, id).await {
        Ok(m) => m,
        Err(e) => {
            crate::tlog!("[hls] {e:#}, thử iOS");
            from_ios(core, id).await.map_err(|e2| anyhow!("{e:#}; {e2:#}"))?
        }
    };
    crate::tlog!("[hls] {id}: dùng client {}", m.client);
    let mut c = CACHE.lock().unwrap();
    let map = c.get_or_insert_with(HashMap::new);
    map.retain(|_, v| v.at.elapsed() < Duration::from_secs(4 * 3600));
    map.insert(id.to_string(), m.clone());
    Ok(m)
}

/// UA đã dùng để lấy danh sách phát (tải đoạn phải cùng UA).
pub fn ua_for(id: &str) -> Option<&'static str> {
    CACHE.lock().unwrap().as_ref()?.get(id).map(|m| m.ua)
}
