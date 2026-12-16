import Foundation

/// 진단용 요청 기록. memory에만 두고, 앱을 끄면 사라진다.
/// cookie와 기기 ID는 넣지 않는다. 경로의 ID는 `{id}`로 가리고, 응답은 key 이름과 상태 값만 요약한다.
@MainActor
final class RequestLog: ObservableObject {
    struct Entry: Identifiable {
        let id = UUID()
        let time = Date()
        let method: String
        let path: String
        let result: String
        let detail: String
    }

    @Published private(set) var entries: [Entry] = []

    private let limit = 50

    func record(method: String, url: URL?, result: String, detail: String) {
        let entry = Entry(method: method, path: Self.maskedPath(url), result: result, detail: detail)
        entries.insert(entry, at: 0)
        if entries.count > limit {
            entries.removeLast(entries.count - limit)
        }
    }

    func clear() {
        entries.removeAll()
    }

    /// 기기 ID가 오는 자리(`/proxy/ctoc/{종류}/` 다음)는 언제나 가리고, 그 밖에도 숫자가 들어 있는 경로 조각은 가린다.
    static func maskedPath(_ url: URL?) -> String {
        guard let url = url else { return "?" }
        let parts = url.path.split(separator: "/").map { String($0) }
        let firstID = parts.firstIndex(of: "ctoc").map { $0 + 2 } ?? parts.count
        var masked: [String] = []
        for (index, part) in parts.enumerated() {
            let hasDigit = part.contains(where: { $0.isNumber })
            masked.append(index >= firstID || hasDigit ? "{id}" : part)
        }
        var text = "/" + masked.joined(separator: "/")
        if let query = url.query, !query.isEmpty {
            text += "?" + query
        }
        return text
    }

    /// 응답 본문의 모양을 요약한다. 결과 코드, `data`의 key 이름, `statusList`의 값만 쓴다.
    static func describe(_ data: Data) -> String {
        guard !data.isEmpty else { return "본문 없음" }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any] else {
            return "JSON 객체가 아님 (\(data.count) bytes)"
        }

        var parts: [String] = []
        for key in ["resultStatus", "resultCode", "errorCode", "resultMessage"] {
            if let value = root[key], !(value is NSNull) {
                parts.append("\(key)=\(value)")
            }
        }

        if let payload = root["data"] as? [String: Any] {
            parts.append("data{\(payload.keys.sorted().joined(separator: ","))}")
            if let list = payload["deviceList"] as? [Any] {
                parts.append("deviceList \(list.count)개")
            }
            if let status = payload["statusList"] as? [[String: Any]] {
                let pairs = status.map { item -> String in
                    let command = item["command"].map { "\($0)" } ?? "?"
                    let value = item["value"].map { "\($0)" } ?? "?"
                    return "\(command)=\(value)"
                }
                parts.append("statusList[\(pairs.joined(separator: ", "))]")
            } else if payload["statusList"] != nil {
                parts.append("statusList는 배열이 아님")
            }
        } else if root["data"] != nil {
            parts.append("data는 객체가 아님")
        } else {
            parts.append("data 없음")
        }
        return parts.joined(separator: " · ")
    }
}
