import Foundation

public enum UpdateCheckResult: Equatable {
    case upToDate(currentVersion: String)
    case updateAvailable(latestVersion: String, releaseURL: URL, releaseNotes: String)
    case failed(message: String)
}

/// Lightweight, strictly on-demand GitHub Releases version checker using macOS native URLSession.
/// Zero background networking, zero third-party frameworks, zero persistent cache.
public enum UpdateChecker {
    public static let releasesPageURL = URL(string: "https://github.com/janzen0816/ClipLite/releases")!
    public static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/janzen0816/ClipLite/releases/latest")!

    public static var currentVersion: String {
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return version
        }
        return "1.2.1"
    }

    public static func normalizedVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    /// Compares dot-separated semantic versions (e.g. "v1.2.1" > "1.2.0", "1.10" > "1.2.9").
    public static func isVersion(_ remote: String, newerThan local: String) -> Bool {
        let remoteParts = parseNumericComponents(remote)
        let localParts = parseNumericComponents(local)
        guard !remoteParts.isEmpty else { return false }

        let count = max(remoteParts.count, localParts.count)
        for index in 0..<count {
            let r = index < remoteParts.count ? remoteParts[index] : 0
            let l = index < localParts.count ? localParts[index] : 0
            if r != l {
                return r > l
            }
        }
        return false
    }

    private static func parseNumericComponents(_ raw: String) -> [Int] {
        let stripped = normalizedVersion(raw)
        let core = stripped.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: true).first ?? Substring(stripped)
        return core.split(separator: ".").compactMap { Int($0) }
    }

    public static func checkForUpdates(
        currentVersion: String = UpdateChecker.currentVersion,
        completion: @escaping (UpdateCheckResult) -> Void
    ) {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 12

        let session = URLSession(configuration: config)
        var request = URLRequest(url: latestReleaseAPIURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("ClipLite/\(normalizedVersion(currentVersion))", forHTTPHeaderField: "User-Agent")

        let task = session.dataTask(with: request) { data, response, error in
            defer { session.finishTasksAndInvalidate() }

            if let error {
                DispatchQueue.main.async {
                    completion(.failed(message: "无法连接到 GitHub（\(error.localizedDescription)）。"))
                }
                return
            }

            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                let reason = http.statusCode == 403
                    ? "GitHub 接口暂时达到访问频率限制，请稍后重试或直接打开网页查看。"
                    : "服务器返回状态码 \(http.statusCode)。"
                DispatchQueue.main.async {
                    completion(.failed(message: reason))
                }
                return
            }

            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tagName = json["tag_name"] as? String else {
                DispatchQueue.main.async {
                    completion(.failed(message: "解析版本信息失败，可直接前往 GitHub 发布页查看。"))
                }
                return
            }

            let latest = normalizedVersion(tagName)
            let current = normalizedVersion(currentVersion)

            if isVersion(latest, newerThan: current) {
                let htmlURLString = json["html_url"] as? String
                let targetURL = htmlURLString.flatMap(URL.init(string:)) ?? releasesPageURL
                let rawNotes = (json["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let notes = summarizeNotes(rawNotes)
                DispatchQueue.main.async {
                    completion(.updateAvailable(latestVersion: latest, releaseURL: targetURL, releaseNotes: notes))
                }
            } else {
                DispatchQueue.main.async {
                    completion(.upToDate(currentVersion: current))
                }
            }
        }
        task.resume()
    }

    private static func summarizeNotes(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        // Keep the alert body crisp by filtering out long markdown tables or download sections.
        var lines: [String] = []
        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## 下载") || line.hasPrefix("### 下载") {
                break
            }
            if line.isEmpty {
                if lines.last != "" && !lines.isEmpty {
                    lines.append("")
                }
                continue
            }
            // Strip lightweight markdown heading/bold markers for clean NSAlert display.
            var cleaned = line
            while cleaned.hasPrefix("#") {
                cleaned = String(cleaned.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            cleaned = cleaned.replacingOccurrences(of: "**", with: "")
            cleaned = cleaned.replacingOccurrences(of: "`", with: "")
            lines.append(cleaned)
            if lines.count >= 14 {
                lines.append("……完整更新日志请前往发布页查看")
                break
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
