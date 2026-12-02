//! Nhập / xuất danh sách kênh: NewPipe JSON, FreeTube, OPML, Google Takeout CSV.

use anyhow::{bail, Result};
use serde_json::{json, Value};

fn channel_id_from_url(u: &str) -> Option<String> {
    let i = u.find("channel/").map(|i| i + 8).or_else(|| u.find("channel_id=").map(|i| i + 11))?;
    let id: String = u[i..].chars().take_while(|c| c.is_ascii_alphanumeric() || *c == '_' || *c == '-').collect();
    (id.len() == 24 && id.starts_with("UC")).then_some(id)
}

fn push(out: &mut Vec<(String, String)>, id: String, name: String) {
    if !out.iter().any(|(i, _)| *i == id) {
        out.push((id, name));
    }
}

fn xml_attr(tag: &str, name: &str) -> Option<String> {
    let k = format!("{name}=\"");
    let i = tag.find(&k)? + k.len();
    let j = tag[i..].find('"')?;
    Some(
        tag[i..i + j]
            .replace("&amp;", "&")
            .replace("&quot;", "\"")
            .replace("&#39;", "'")
            .replace("&apos;", "'")
            .replace("&lt;", "<")
            .replace("&gt;", ">"),
    )
}

/// Đọc tệp xuất từ app khác, trả về [(id kênh, tên)].
pub fn parse(text: &str) -> Result<Vec<(String, String)>> {
    let t = text.trim_start_matches('\u{feff}').trim();
    let mut out = Vec::new();
    if t.starts_with('{') || t.starts_with('[') {
        // NewPipe: {"subscriptions":[{"url":..,"name":..}]}
        // FreeTube (profiles): [{"subscriptions":[{"id":..,"name":..}]}] hoặc mỗi dòng một JSON
        let docs: Vec<Value> = match serde_json::from_str::<Value>(t) {
            Ok(v) => vec![v],
            Err(_) => t.lines().filter_map(|l| serde_json::from_str(l).ok()).collect(),
        };
        fn walk(v: &Value, out: &mut Vec<(String, String)>) {
            match v {
                Value::Array(a) => a.iter().for_each(|x| walk(x, out)),
                Value::Object(o) => {
                    if let Some(subs) = o.get("subscriptions").and_then(|s| s.as_array()) {
                        for s in subs {
                            let name = s["name"].as_str().unwrap_or("").to_string();
                            let id = s["id"]
                                .as_str()
                                .filter(|x| x.len() == 24 && x.starts_with("UC"))
                                .map(String::from)
                                .or_else(|| s["url"].as_str().and_then(channel_id_from_url));
                            if let Some(id) = id {
                                push(out, id, name);
                            }
                        }
                    }
                    if let Some(p) = o.get("profiles") {
                        walk(p, out);
                    }
                }
                _ => {}
            }
        }
        docs.iter().for_each(|d| walk(d, &mut out));
    } else if t.starts_with('<') {
        // OPML: <outline text="Tên" xmlUrl="...channel_id=UC..."/>
        for part in t.split("<outline").skip(1) {
            let tag = &part[..part.find('>').unwrap_or(part.len())];
            let Some(id) = xml_attr(tag, "xmlUrl").and_then(|u| channel_id_from_url(&u)) else { continue };
            let name = xml_attr(tag, "title").or_else(|| xml_attr(tag, "text")).unwrap_or_default();
            push(&mut out, id, name);
        }
    } else {
        // Google Takeout CSV: Channel Id,Channel Url,Channel Title
        for line in t.lines() {
            let cols: Vec<&str> = line.splitn(3, ',').collect();
            if cols.len() < 2 {
                continue;
            }
            let id = cols[0].trim();
            let id = if id.len() == 24 && id.starts_with("UC") {
                id.to_string()
            } else if let Some(x) = channel_id_from_url(cols[1]) {
                x
            } else {
                continue;
            };
            let name = cols.get(2).map(|s| s.trim().trim_matches('"').to_string()).unwrap_or_default();
            push(&mut out, id, name);
        }
    }
    if out.is_empty() {
        bail!("Không đọc được kênh nào từ tệp này (hỗ trợ NewPipe, FreeTube, OPML, Google Takeout CSV)");
    }
    Ok(out)
}

fn xml_esc(s: &str) -> String {
    s.replace('&', "&amp;").replace('"', "&quot;").replace('<', "&lt;").replace('>', "&gt;")
}

/// Xuất danh sách kênh. `format`: newpipe | opml | csv
pub fn export(subs: &[(String, String)], format: &str) -> Result<(String, &'static str)> {
    Ok(match format {
        "opml" => {
            let mut s = String::from(
                "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<opml version=\"1.1\">\n<head><title>Tube</title></head>\n<body>\n<outline text=\"YouTube\" title=\"YouTube\">\n",
            );
            for (id, name) in subs {
                let n = xml_esc(name);
                s.push_str(&format!(
                    "<outline type=\"rss\" text=\"{n}\" title=\"{n}\" xmlUrl=\"https://www.youtube.com/feeds/videos.xml?channel_id={id}\" htmlUrl=\"https://www.youtube.com/channel/{id}\"/>\n"
                ));
            }
            s.push_str("</outline>\n</body>\n</opml>\n");
            (s, "opml")
        }
        "csv" => {
            let mut s = String::from("Channel Id,Channel Url,Channel Title\n");
            for (id, name) in subs {
                s.push_str(&format!("{id},http://www.youtube.com/channel/{id},{}\n", name.replace(',', " ")));
            }
            (s, "csv")
        }
        _ => {
            let list: Vec<Value> = subs
                .iter()
                .map(|(id, name)| json!({"service_id": 0, "url": format!("https://www.youtube.com/channel/{id}"), "name": name}))
                .collect();
            (serde_json::to_string_pretty(&json!({"app_version": "0.24.0", "app_version_int": 990, "subscriptions": list}))?, "json")
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    const A: &str = "UCaaaaaaaaaaaaaaaaaaaaaa";
    const B: &str = "UCbbbbbbbbbbbbbbbbbbbbbb";

    #[test]
    fn newpipe_roundtrip() {
        let subs = vec![(A.to_string(), "Kênh A".to_string()), (B.to_string(), "B & co".to_string())];
        for f in ["newpipe", "opml", "csv"] {
            let (s, _) = export(&subs, f).unwrap();
            let back = parse(&s).unwrap();
            assert_eq!(back.len(), 2, "{f}");
            assert_eq!(back[0].0, A);
            assert_eq!(back[1].1.replace(" & ", " & "), if f == "csv" { "B & co" } else { "B & co" });
        }
    }

    #[test]
    fn freetube() {
        let t = format!("{{\"name\":\"All\",\"subscriptions\":[{{\"id\":\"{A}\",\"name\":\"A\"}}]}}\n{{\"name\":\"x\",\"subscriptions\":[{{\"id\":\"{B}\",\"name\":\"B\"}}]}}");
        assert_eq!(parse(&t).unwrap().len(), 2);
    }

    #[test]
    fn takeout() {
        let t = format!("\u{feff}Channel Id,Channel Url,Channel Title\n{A},http://www.youtube.com/channel/{A},Tên, có phẩy\n");
        let r = parse(&t).unwrap();
        assert_eq!(r, vec![(A.to_string(), "Tên, có phẩy".to_string())]);
    }
}
