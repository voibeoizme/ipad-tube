import Foundation

struct CoreError: Error {
    let message: String
}

/// Cầu nối tới lõi Rust (libtubecore.a).
final class Core {
    static let shared = Core()
    private(set) var port: UInt16 = 0
    private let queue = DispatchQueue(label: "tube.core", qos: .userInitiated, attributes: .concurrent)

    func start() {
        // Application Support (không phải Caches): iOS có thể xoá Caches khi thiếu chỗ,
        // làm mất phiên đăng nhập Google.
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tubecore", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
        port = dir.path.withCString { tube_init($0) }
        NSLog("tubecore port %d", Int(port))
    }

    func local(_ path: String) -> URL? {
        return URL(string: "http://127.0.0.1:\(port)\(path)")
    }

    func thumbURL(_ id: String, hq: Bool = false) -> URL? {
        return local("/thumb/\(id)" + (hq ? "?s=hq" : ""))
    }

    func imageURL(_ remote: String?) -> URL? {
        guard let r = remote, !r.isEmpty else { return nil }
        let enc = r.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? r
        return local("/img?u=\(enc)")
    }

    /// Ghi một dòng vào nhật ký phát (cùng chỗ với log của lõi).
    func log(_ text: String) {
        NSLog("tube: %@", text)
        call("log", ["text": text]) { _ in }
    }

    /// Gọi lõi ở luồng nền, trả kết quả về luồng chính.
    func call(_ method: String, _ args: [String: Any] = [:], done: @escaping (Result<Any, CoreError>) -> Void) {
        queue.async {
            let data = (try? JSONSerialization.data(withJSONObject: args, options: [])) ?? Data("{}".utf8)
            let argStr = String(data: data, encoding: .utf8) ?? "{}"
            let ptr: UnsafeMutablePointer<CChar>? = method.withCString { m in
                argStr.withCString { a in tube_call(m, a) }
            }
            var result: Result<Any, CoreError> = .failure(CoreError(message: "Lõi không trả lời"))
            if let ptr = ptr {
                let s = String(cString: ptr)
                tube_free(ptr)
                if let obj = (try? JSONSerialization.jsonObject(with: Data(s.utf8), options: [.allowFragments])) as? [String: Any] {
                    if let err = obj["error"] as? String {
                        result = .failure(CoreError(message: err))
                    } else {
                        result = .success(obj["ok"] ?? NSNull())
                    }
                }
            }
            DispatchQueue.main.async { done(result) }
        }
    }
}
