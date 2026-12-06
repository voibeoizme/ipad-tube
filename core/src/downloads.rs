//! Tải video về máy để xem không cần mạng (giống mục Downloads của Stream Tube).
//!
//! Tải luồng hình H.264 (chỉ hình) và luồng tiếng AAC riêng, từng đoạn 4 MB qua
//! `proxy::itag_range` (thử lại, tự lấy link mới). Không cần ghép: app iOS phát hai
//! tệp cùng lúc bằng AVMutableComposition. Chỉ nghe thì chỉ tải tiếng.
//!
//! Lõi chỉ lo việc tải; danh sách video đã tải do app lưu.

use crate::{api, dash, proxy, Core};
use anyhow::{anyhow, bail, Result};
use serde_json::{json, Value};
use std::io::Write;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

const CHUNK: u64 = 4 << 20;

#[derive(Clone)]
pub struct Job {
    pub id: String,
    pub quality: u32,
    pub total: u64,
    pub done: u64,
    pub state: &'static str,
    pub error: Option<String>,
    pub video: Option<String>,
    pub audio: Option<String>,
    pub cancel: Arc<AtomicBool>,
}

impl Job {
    fn json(&self) -> Value {
        json!({
            "id": self.id, "quality": self.quality, "total": self.total, "done": self.done,
            "state": self.state, "error": self.error, "video": self.video, "audio": self.audio,
        })
    }
}

fn update(core: &Core, id: &str, f: impl FnOnce(&mut Job)) {
    if let Some(j) = core.downloads.lock().unwrap().get_mut(id) {
        f(j);
    }
}

/// Bắt đầu tải. `dir`: thư mục lưu (Documents/Downloads của app).
pub async fn start(core: &Arc<Core>, id: &str, q: u32, audio_only: bool, dir: &str) -> Result<Value> {
    if dir.is_empty() {
        bail!("thiếu thư mục lưu");
    }
    if let Some(j) = core.downloads.lock().unwrap().get(id) {
        if j.state == "downloading" {
            return Ok(j.json());
        }
    }
    let p = api::player(core, id, false).await?;
    if p.details.is_live {
        bail!("Không tải được video đang phát trực tiếp");
    }
    let (vids, audio) = dash::pick(&p, q).ok_or_else(|| anyhow!("Video này không có định dạng tải được"))?;
    let video = if audio_only { None } else { vids.first().map(|v| (v.itag, v.size, api::quality(v.width, v.height))) };
    let audio_t = (audio.itag, Some(audio.size));
    let mut parts: Vec<(u32, u64, String)> = Vec::new();
    std::fs::create_dir_all(dir)?;
    if let Some((itag, size, _)) = video {
        let n = match size {
            Some(n) if n > 0 => n,
            _ => len(core, id, itag).await?,
        };
        parts.push((itag, n, format!("{dir}/{id}.v.mp4")));
    }
    let an = match audio_t.1 {
        Some(n) if n > 0 => n,
        _ => len(core, id, audio_t.0).await?,
    };
    parts.push((audio_t.0, an, format!("{dir}/{id}.a.m4a")));
    let total: u64 = parts.iter().map(|p| p.1).sum();
    let cancel = Arc::new(AtomicBool::new(false));
    let job = Job {
        id: id.to_string(),
        quality: video.map(|v| v.2).unwrap_or(0),
        total,
        done: 0,
        state: "downloading",
        error: None,
        video: None,
        audio: None,
        cancel: cancel.clone(),
    };
    let out = job.json();
    core.downloads.lock().unwrap().insert(id.to_string(), job);
    let core2 = core.clone();
    let id2 = id.to_string();
    tokio::spawn(async move {
        let res = run(&core2, &id2, &parts, &cancel).await;
        update(&core2, &id2, |j| match res {
            Ok(()) => {
                j.state = "done";
                j.done = j.total;
                for (_, _, path) in &parts {
                    if path.ends_with(".v.mp4") {
                        j.video = Some(path.clone());
                    } else {
                        j.audio = Some(path.clone());
                    }
                }
            }
            Err(e) => {
                for (_, _, path) in &parts {
                    let _ = std::fs::remove_file(format!("{path}.part"));
                }
                if cancel.load(Ordering::Relaxed) {
                    j.state = "cancelled";
                } else {
                    j.state = "error";
                    j.error = Some(format!("{e:#}"));
                }
            }
        });
    });
    Ok(out)
}

async fn len(core: &Arc<Core>, id: &str, itag: u32) -> Result<u64> {
    proxy::stream_len(core, id, itag).await
}

async fn run(core: &Arc<Core>, id: &str, parts: &[(u32, u64, String)], cancel: &AtomicBool) -> Result<()> {
    for (itag, size, path) in parts {
        let tmp = format!("{path}.part");
        let mut f = std::fs::File::create(&tmp)?;
        let mut pos = 0u64;
        while pos < *size {
            if cancel.load(Ordering::Relaxed) {
                bail!("đã huỷ");
            }
            let end = (pos + CHUNK - 1).min(size - 1);
            let b = proxy::itag_range(core, id, *itag, pos, end).await?;
            let b = &b[..((end - pos + 1) as usize).min(b.len())];
            f.write_all(b)?;
            pos += b.len() as u64;
            let n = b.len() as u64;
            update(core, id, |j| j.done += n);
        }
        f.flush()?;
        drop(f);
        std::fs::rename(&tmp, path)?;
    }
    Ok(())
}

pub fn status(core: &Core) -> Value {
    let map = core.downloads.lock().unwrap();
    json!(map.values().map(Job::json).collect::<Vec<_>>())
}

pub fn cancel(core: &Core, id: &str) -> Value {
    let mut map = core.downloads.lock().unwrap();
    if let Some(j) = map.get(id) {
        j.cancel.store(true, Ordering::Relaxed);
        if j.state != "downloading" {
            map.remove(id);
        }
    }
    Value::Null
}

/// Bản chép lời (phụ đề) dạng .txt hoặc .srt, như nút "Transcript" của Stream Tube.
pub async fn transcript(core: &Arc<Core>, id: &str, format: &str) -> Result<Value> {
    let p = api::player(core, id, false).await?;
    let i = *proxy::pick_subs(&p).first().ok_or_else(|| anyhow!("Video không có phụ đề"))?;
    let sub = &p.subtitles[i];
    let mut url = url::Url::parse(&sub.url)?;
    let pairs: Vec<(String, String)> =
        url.query_pairs().filter(|(k, _)| k != "fmt").map(|(k, v)| (k.into_owned(), v.into_owned())).collect();
    url.query_pairs_mut().clear().extend_pairs(pairs).append_pair("fmt", "vtt");
    let vtt = core.http.get(url.as_str()).send().await?.text().await?;
    let cues = parse_vtt(&vtt);
    let mut cues_json = Vec::new();
    let mut last_cue = String::new();
    for (a, _, t) in &cues {
        if *t == last_cue {
            continue;
        }
        last_cue = t.clone();
        let secs = parse_vtt_secs(a);
        let raw = a.split('.').next().unwrap_or(a);
        let label = raw.strip_prefix("00:").unwrap_or(raw).trim_start_matches('0');
        let label = if label.is_empty() || label.starts_with(':') {
            if label.starts_with(':') { format!("0{label}") } else { "0:00".into() }
        } else {
            label.to_string()
        };
        cues_json.push(json!({ "t": secs, "label": label, "text": t }));
    }
    let text = if format == "srt" {
        let mut s = String::new();
        for (n, (a, b, t)) in cues.iter().enumerate() {
            s.push_str(&format!("{}\n{} --> {}\n{}\n\n", n + 1, a.replace('.', ","), b.replace('.', ","), t));
        }
        s
    } else {
        let mut s = String::new();
        let mut last = String::new();
        for (a, _, t) in &cues {
            if *t == last {
                continue;
            }
            s.push_str(&format!("[{}] {}\n", a.split('.').next().unwrap_or(a), t));
            last = t.clone();
        }
        s
    };
    Ok(json!({"text": text, "cues": cues_json, "lang": sub.lang_name, "ext": if format == "srt" { "srt" } else { "txt" }}))
}

fn parse_vtt_secs(a: &str) -> f64 {
    let mut parts = a.split(':').collect::<Vec<_>>();
    parts.reverse();
    let s = parts.first().and_then(|v| v.parse::<f64>().ok()).unwrap_or(0.0);
    let m = parts.get(1).and_then(|v| v.parse::<f64>().ok()).unwrap_or(0.0);
    let h = parts.get(2).and_then(|v| v.parse::<f64>().ok()).unwrap_or(0.0);
    h * 3600.0 + m * 60.0 + s
}

/// (bắt đầu, kết thúc, chữ) — bỏ thẻ định dạng, gộp dòng.
pub fn parse_vtt(vtt: &str) -> Vec<(String, String, String)> {
    let mut out = Vec::new();
    let mut lines = vtt.lines().peekable();
    while let Some(l) = lines.next() {
        if let Some((a, b)) = l.split_once(" --> ") {
            let fix = |t: &str| {
                let t = t.trim();
                if t.matches(':').count() == 1 { format!("00:{t}") } else { t.to_string() }
            };
            let b = b.split_whitespace().next().unwrap_or("");
            let mut text = Vec::new();
            while let Some(n) = lines.peek() {
                if n.trim().is_empty() {
                    break;
                }
                text.push(strip_tags(n));
                lines.next();
            }
            let t = text.join(" ").trim().to_string();
            if !t.is_empty() {
                out.push((fix(a), fix(b), t));
            }
        }
    }
    out
}

fn strip_tags(s: &str) -> String {
    let mut out = String::new();
    let mut inside = false;
    for c in s.chars() {
        match c {
            '<' => inside = true,
            '>' => inside = false,
            _ if !inside => out.push(c),
            _ => {}
        }
    }
    out.replace("&amp;", "&").replace("&lt;", "<").replace("&gt;", ">").replace("&nbsp;", " ")
}

#[cfg(test)]
mod tests {
    #[test]
    fn vtt() {
        let v = "WEBVTT\n\n00:00.000 --> 00:01.500 align:start\n<c>xin</c> chào\n\n00:01:02.000 --> 00:01:03.000\nhai\ndòng\n";
        let c = super::parse_vtt(v);
        assert_eq!(c.len(), 2);
        assert_eq!(c[0], ("00:00:00.000".into(), "00:00:01.500".into(), "xin chào".into()));
        assert_eq!(c[1].2, "hai dòng");
    }
}
