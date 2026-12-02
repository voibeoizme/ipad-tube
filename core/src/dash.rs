//! Đổi luồng DASH của YouTube (MP4 phân mảnh, hình và tiếng tách riêng) thành HLS fMP4.
//!
//! Mỗi tệp MP4 của YouTube có hộp `sidx` liệt kê vị trí từng đoạn (vài giây). Ta đọc
//! hộp đó rồi viết danh sách phát HLS trỏ tới từng đoạn theo khoảng byte. AVPlayer
//! (iOS 10+) phát được HLS fMP4 và tự ghép hình với tiếng.

use crate::api::quality;
use anyhow::{bail, Result};
use rustypipe::model::{AudioCodec, AudioFormat, AudioStream, VideoCodec, VideoFormat, VideoPlayer, VideoStream};
use std::fmt::Write;

#[derive(Debug, Clone, PartialEq)]
pub struct Seg {
    pub start: u64,
    /// byte cuối (tính cả)
    pub end: u64,
    pub dur: f64,
}

#[derive(Debug, Clone)]
pub struct Index {
    pub init: (u64, u64),
    pub segs: Vec<Seg>,
}

fn be32(b: &[u8], i: usize) -> Option<u64> {
    Some(u32::from_be_bytes(b.get(i..i + 4)?.try_into().ok()?) as u64)
}
fn be64(b: &[u8], i: usize) -> Option<u64> {
    Some(u64::from_be_bytes(b.get(i..i + 8)?.try_into().ok()?))
}
fn be16(b: &[u8], i: usize) -> Option<u64> {
    Some(u16::from_be_bytes(b.get(i..i + 2)?.try_into().ok()?) as u64)
}

/// Đọc hộp sidx. `buf` bắt đầu đúng tại hộp, `offset` là vị trí của hộp trong tệp.
pub fn parse_sidx(buf: &[u8], offset: u64) -> Result<Vec<Seg>> {
    let Some(mut size) = be32(buf, 0) else { bail!("sidx quá ngắn") };
    if buf.get(4..8) != Some(b"sidx") {
        bail!("không thấy hộp sidx");
    }
    let mut p = 8;
    if size == 1 {
        size = be64(buf, 8).unwrap_or(0);
        p = 16;
    }
    let version = buf[p];
    p += 4; // version + flags
    p += 4; // reference_ID
    let Some(timescale) = be32(buf, p).filter(|t| *t > 0) else { bail!("sidx hỏng") };
    p += 4;
    let first_offset = if version == 0 {
        p += 4;
        let o = be32(buf, p);
        p += 4;
        o
    } else {
        p += 8;
        let o = be64(buf, p);
        p += 8;
        o
    };
    let Some(first_offset) = first_offset else { bail!("sidx hỏng") };
    p += 2; // reserved
    let Some(count) = be16(buf, p) else { bail!("sidx hỏng") };
    p += 2;
    let mut pos = offset + size + first_offset;
    let mut segs = Vec::with_capacity(count as usize);
    for _ in 0..count {
        let (Some(r), Some(d)) = (be32(buf, p), be32(buf, p + 4)) else { bail!("sidx bị cắt") };
        p += 12;
        let len = r & 0x7fff_ffff;
        if len == 0 {
            continue;
        }
        segs.push(Seg { start: pos, end: pos + len - 1, dur: d as f64 / timescale as f64 });
        pos += len;
    }
    if segs.is_empty() {
        bail!("sidx không có đoạn nào");
    }
    Ok(segs)
}

fn codecs(mime: &str) -> Option<&str> {
    let i = mime.find("codecs=\"")? + 8;
    let j = mime[i..].find('"')?;
    Some(&mime[i..i + j])
}

fn dash_ok_v(s: &VideoStream) -> bool {
    s.codec == VideoCodec::Avc1 && s.format == VideoFormat::Mp4 && s.index_range.is_some() && s.init_range.is_some()
}

fn dash_ok_a(s: &AudioStream) -> bool {
    s.codec == AudioCodec::Mp4a && s.format == AudioFormat::M4a && s.index_range.is_some() && s.init_range.is_some()
}

/// Chọn các luồng hình H.264 (từ q trở xuống, mỗi mức một luồng, ưu tiên ≤30 khung/giây)
/// và một luồng tiếng AAC (bản gốc, chất lượng cao nhất).
pub fn pick(p: &VideoPlayer, q: u32) -> Option<(Vec<&VideoStream>, &AudioStream)> {
    let audio = p
        .audio_streams
        .iter()
        .filter(|a| dash_ok_a(a) && a.track.as_ref().map_or(true, |t| t.is_default))
        .max_by_key(|a| a.bitrate)
        .or_else(|| p.audio_streams.iter().filter(|a| dash_ok_a(a)).max_by_key(|a| a.bitrate))?;
    let mut vids: Vec<&VideoStream> =
        p.video_only_streams.iter().filter(|v| dash_ok_v(v) && quality(v.width, v.height) <= q).collect();
    // cao nhất trước; cùng mức thì ưu tiên ≤30fps rồi bitrate thấp hơn (đỡ nặng cho chip A7)
    vids.sort_by_key(|v| (std::cmp::Reverse(quality(v.width, v.height)), v.fps > 30, v.bitrate));
    let mut seen = Vec::new();
    vids.retain(|v| {
        let qq = quality(v.width, v.height);
        if seen.contains(&qq) {
            false
        } else {
            seen.push(qq);
            true
        }
    });
    if vids.is_empty() {
        return None;
    }
    Some((vids, audio))
}

pub fn master(id: &str, vids: &[&VideoStream], audio: &AudioStream) -> String {
    let acodec = codecs(&audio.mime).unwrap_or("mp4a.40.2");
    let mut s = String::from("#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-INDEPENDENT-SEGMENTS\n");
    let _ = writeln!(
        s,
        "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"aud\",NAME=\"Audio\",DEFAULT=YES,AUTOSELECT=YES,URI=\"/dash/{id}/{}/index.m3u8\"",
        audio.itag
    );
    for v in vids {
        let vcodec = codecs(&v.mime).unwrap_or("avc1.4d401f");
        let bw = v.bitrate.max(v.average_bitrate) as u64 + audio.bitrate as u64;
        let _ = writeln!(
            s,
            "#EXT-X-STREAM-INF:BANDWIDTH={bw},RESOLUTION={}x{},FRAME-RATE={},CODECS=\"{vcodec},{acodec}\",AUDIO=\"aud\"\n/dash/{id}/{}/index.m3u8",
            v.width,
            v.height,
            v.fps.max(1),
            v.itag
        );
    }
    s
}

pub fn media(id: &str, itag: u32, idx: &Index) -> String {
    let target = idx.segs.iter().map(|x| x.dur).fold(1.0f64, f64::max).ceil() as u64;
    let mut s = format!(
        "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:{target}\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-INDEPENDENT-SEGMENTS\n#EXT-X-MAP:URI=\"/dseg/{id}/{itag}/{}-{}\"\n",
        idx.init.0, idx.init.1
    );
    for g in &idx.segs {
        let _ = writeln!(s, "#EXTINF:{:.3},\n/dseg/{id}/{itag}/{}-{}", g.dur, g.start, g.end);
    }
    s.push_str("#EXT-X-ENDLIST\n");
    s
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sidx(refs: &[(u32, u32)], first_offset: u32) -> Vec<u8> {
        let mut b = Vec::new();
        let size = 32 + 12 * refs.len() as u32;
        b.extend(size.to_be_bytes());
        b.extend(b"sidx");
        b.extend([0, 0, 0, 0]); // v0
        b.extend(1u32.to_be_bytes());
        b.extend(1000u32.to_be_bytes()); // timescale
        b.extend(0u32.to_be_bytes());
        b.extend(first_offset.to_be_bytes());
        b.extend(0u16.to_be_bytes());
        b.extend((refs.len() as u16).to_be_bytes());
        for (len, dur) in refs {
            b.extend(len.to_be_bytes());
            b.extend(dur.to_be_bytes());
            b.extend(0x9000_0000u32.to_be_bytes());
        }
        b
    }

    #[test]
    fn parses_sidx() {
        let b = sidx(&[(100, 5000), (50, 2500)], 0);
        let segs = parse_sidx(&b, 741).unwrap();
        let base = 741 + b.len() as u64;
        assert_eq!(segs[0], Seg { start: base, end: base + 99, dur: 5.0 });
        assert_eq!(segs[1], Seg { start: base + 100, end: base + 149, dur: 2.5 });
        let idx = Index { init: (0, 740), segs };
        let m = media("abcdefghijk", 136, &idx);
        assert!(m.contains("#EXT-X-MAP:URI=\"/dseg/abcdefghijk/136/0-740\""));
        assert!(m.contains("#EXT-X-TARGETDURATION:5"));
        assert!(m.ends_with("#EXT-X-ENDLIST\n"));
    }

    #[test]
    fn codec_from_mime() {
        assert_eq!(codecs("video/mp4; codecs=\"avc1.640028\""), Some("avc1.640028"));
    }
}
