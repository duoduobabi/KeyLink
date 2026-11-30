import Foundation

/// GitHub Release 信息（只取界面需要的字段）
struct ReleaseInfo {
    let tag: String          // 原始 tag，如 "v1.0.0"
    let version: String      // 去掉 v 的数字版本，如 "1.0.0"
    let htmlURL: URL         // release 页面，供用户手动下载
    let body: String         // 发行说明，可能为空
}

enum UpdateCheckError: Error {
    case badStatus(Int)
    case parseFailed
}

/// 通过 GitHub 公开的 releases/latest 接口检查更新。
/// 匿名请求（带 User-Agent），额度 60 次/小时，对手动检查 + 每天一次自动检查完全够用。
final class UpdateChecker {
    private let session: URLSession
    private let endpoint = URL(string: "https://api.github.com/repos/duoduobabi/KeyLink/releases/latest")!

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.httpAdditionalHeaders = ["User-Agent": "KeyLink"]
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
    }

    func checkLatest(completion: @escaping (Result<ReleaseInfo, Error>) -> Void) {
        session.dataTask(with: endpoint) { data, response, error in
            if let error = error {
                completion(.failure(error))
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard (200...299).contains(status) else {
                completion(.failure(UpdateCheckError.badStatus(status)))
                return
            }
            guard let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String,
                  let html = json["html_url"] as? String,
                  let url = URL(string: html) else {
                completion(.failure(UpdateCheckError.parseFailed))
                return
            }
            let info = ReleaseInfo(
                tag: tag,
                version: Self.stripV(tag),
                htmlURL: url,
                body: json["body"] as? String ?? ""
            )
            completion(.success(info))
        }.resume()
    }

    /// "v1.2.3" -> "1.2.3"
    static func stripV(_ tag: String) -> String {
        tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag
    }

    /// 逐段数字比较，remote 更新返回 true。缺段按 0 处理（1.0 vs 1.0.0 视为相等）。
    static func isNewer(_ remote: String, than local: String) -> Bool {
        let r = remote.split(separator: ".").map { Int($0) ?? 0 }
        let l = local.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(r.count, l.count) {
            let rv = i < r.count ? r[i] : 0
            let lv = i < l.count ? l[i] : 0
            if rv != lv { return rv > lv }
        }
        return false
    }
}
