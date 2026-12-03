// Thử phát bằng AVPlayer trên macOS (giống iOS): mở URL, phát, tua tới chỗ chưa tải, ghi log.
// swift tools/avtest.swift <url> [nhãn]
import AVFoundation
import Foundation

let url = URL(string: CommandLine.arguments[1])!
let label = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "?"
let player = AVPlayer()
let item = AVPlayerItem(url: url)
item.preferredForwardBufferDuration = 30
player.replaceCurrentItem(with: item)
player.isMuted = true
let t0 = Date()
func log(_ s: String) { print(String(format: "[%@ %6.1fs] ", label, Date().timeIntervalSince(t0)) + s); fflush(stdout) }

func ranges() -> String {
    item.loadedTimeRanges.map { v -> String in
        let r = v.timeRangeValue
        return String(format: "%.0f-%.0f", r.start.seconds, (r.start + r.duration).seconds)
    }.joined(separator: ",")
}
func state() -> String {
    let st = ["unknown", "ready", "failed"][item.status.rawValue]
    let tc = ["paused", "waiting", "playing"][player.timeControlStatus.rawValue]
    let why = player.reasonForWaitingToPlay?.rawValue ?? ""
    return String(format: "t=%.1f item=%@ tc=%@ %@ keepUp=%d buf=[%@]", player.currentTime().seconds, st, tc, why, item.isPlaybackLikelyToKeepUp ? 1 : 0, ranges())
}

var obs: [Any] = []
let nc = NotificationCenter.default
obs.append(nc.addObserver(forName: .AVPlayerItemNewErrorLogEntry, object: item, queue: .main) { _ in
    if let e = item.errorLog()?.events.last {
        log("ERRLOG \(e.errorStatusCode) \(e.errorDomain) \(e.errorComment ?? "") uri=\(e.uri?.prefix(120) ?? "")")
    }
})
obs.append(nc.addObserver(forName: .AVPlayerItemNewAccessLogEntry, object: item, queue: .main) { _ in
    if let e = item.accessLog()?.events.last {
        log(String(format: "ACCESS bitrate=%.0f observed=%.0f stalls=%d uri=%@", e.indicatedBitrate, e.observedBitrate, e.numberOfStalls, String((e.uri ?? "").prefix(100))))
    }
})
obs.append(nc.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { n in
    log("FAILED_TO_END \((n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error).map { "\($0)" } ?? "")")
})
obs.append(nc.addObserver(forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main) { _ in log("STALLED " + state()) })
let so = item.observe(\.status) { it, _ in
    log("STATUS " + state() + (it.error.map { " error=\($0)" } ?? ""))
}

var step = 0
var seekTarget = 0.0
var checks: [String] = []
func seek(_ frac: Double) {
    let d = item.duration.seconds
    guard d.isFinite, d > 0 else { log("no duration"); return }
    seekTarget = d * frac
    log(String(format: "SEEK -> %.1f (%.0f%%)", seekTarget, frac * 100))
    let ts = Date()
    player.seek(to: CMTime(seconds: seekTarget, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { done in
        log(String(format: "SEEK DONE finished=%d in %.1fs ", done ? 1 : 0, Date().timeIntervalSince(ts)) + state())
    }
}

Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
    step += 1
    log(state())
    switch step {
    case 2: player.play()
    case 15: seek(0.5)
    case 75:
        let ok = abs(player.currentTime().seconds - seekTarget) < 70 && player.currentTime().seconds > seekTarget
        checks.append("seek50=\(ok ? "OK" : "FAIL")")
        seek(0.85)
    case 135:
        let ok = player.currentTime().seconds > seekTarget
        checks.append("seek85=\(ok ? "OK" : "FAIL")")
        seek(0.2)
    case 180:
        let ok = player.currentTime().seconds > seekTarget && player.currentTime().seconds < seekTarget + 60
        checks.append("seek20=\(ok ? "OK" : "FAIL")")
        log("RESULT \(checks.joined(separator: " "))")
        exit(0)
    default: break
    }
}
RunLoop.main.run()
