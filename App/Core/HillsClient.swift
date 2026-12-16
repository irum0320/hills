import Foundation

/// 마이 힐스 로그인 상태와 엘리베이터 호출.
///
/// 지키는 것:
/// - 요청은 사용자가 버튼을 누를 때만 보낸다. 호출은 PUT 1회이고 스스로 다시 보내지 않는다.
/// - access token이 만료됐으면 호출 직전에 갱신을 1회만 시도한다. 실패하면 호출하지 않는다.
/// - token은 기록하지 않는다. 응답은 key 이름과 짧은 상태 값만 요약한다.
/// - 공식 앱은 `device-id`, `brandcd` 같은 header도 보내지만 여기서는 `Authorization`과 `Accept`만 붙인다.
///   (`User-Agent` 같은 기본 header는 URLSession이 붙인다.) 이것만으로 호출된다. (확인됨, 2026-12-16)
/// - 알려진 한계: URLSession이 redirect나 끊긴 연결에서 같은 요청을 스스로 다시 보낼 수 있다. 앱 코드는 다시 보내지 않는다.
@MainActor
final class HillsStore: ObservableObject {
    struct CallResult {
        let time: Date
        let succeeded: Bool
        let text: String
    }

    @Published private(set) var isSignedIn = false
    @Published private(set) var signedInAt: Date?
    @Published private(set) var isSigningIn = false
    @Published private(set) var signInError: String?
    @Published private(set) var isCalling = false
    @Published private(set) var lastCall: CallResult?

    private var tokens: HillsTokens?
    private let auth: HillsAuth
    private let urlSession: URLSession
    private let log: RequestLog

    init(log: RequestLog) {
        let urlSession = Hills.makeURLSession()
        self.urlSession = urlSession
        self.log = log
        auth = HillsAuth(urlSession: urlSession, log: log)
        if let stored = HillsTokenStore.load() {
            tokens = stored
            isSignedIn = true
            signedInAt = stored.signedInAt
        }
    }

    // MARK: - 로그인

    /// 로그인 요청 1회. 성공하면 true.
    func signIn(id: String, password: String) async -> Bool {
        guard !isSigningIn else { return false }
        isSigningIn = true
        signInError = nil
        defer { isSigningIn = false }

        do {
            let received = try await auth.signIn(id: id, password: password)
            tokens = received
            isSignedIn = true
            signedInAt = received.signedInAt
            lastCall = nil
            if !HillsTokenStore.save(received) {
                signInError = "로그인은 됐지만 Keychain에 저장하지 못했습니다. 앱을 끄면 다시 로그인해야 합니다."
            }
            return true
        } catch let error as HillsAuthError {
            signInError = error.userMessage
            return false
        } catch {
            signInError = "로그인하지 못했습니다."
            return false
        }
    }

    /// 이 기기의 token만 지운다. 서버에는 요청을 보내지 않는다.
    func signOut() {
        HillsTokenStore.delete()
        tokens = nil
        isSignedIn = false
        signedInAt = nil
        signInError = nil
        lastCall = nil
    }

    // MARK: - 엘리베이터

    /// 엘리베이터 호출. body 없는 PUT 1회. (확인됨, 2026-12-16 이 앱에서 호출 성공)
    func callElevator() async {
        guard !isCalling, var current = tokens else { return }
        isCalling = true
        defer { isCalling = false }

        if current.expiresAt.timeIntervalSinceNow < 60 {
            do {
                current = try await auth.refresh(current)
                // 갱신을 기다리는 사이에 로그아웃했으면 token을 되살리지 않고 호출도 하지 않는다.
                guard isSignedIn else { return }
                tokens = current
                _ = HillsTokenStore.save(current)
            } catch let error as HillsAuthError {
                // refresh token이 더는 유효하지 않을 때만 token을 지운다. 요청 제한 같은 다른 거절에서는 남겨 둔다.
                if case .rejected(let type, _) = error, type == "NotAuthorizedException" {
                    signOut()
                    finish(false, "마이 힐스 로그인이 만료됐습니다. 설정에서 다시 로그인해 주세요.")
                } else {
                    finish(false, "token을 갱신하지 못해 호출하지 않았습니다. " + error.userMessage)
                }
                return
            } catch {
                finish(false, "token을 갱신하지 못해 호출하지 않았습니다.")
                return
            }
        }

        var request = URLRequest(url: Hills.elevatorURL)
        request.httpMethod = "PUT"
        request.setValue("Bearer " + current.accessToken, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await urlSession.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let summary = Self.summarize(data)
            log.record(method: "PUT", url: request.url, result: "HTTP \(status)", detail: summary)

            if (200..<300).contains(status) {
                finish(true, "호출했습니다. " + summary)
            } else if status == 401 {
                finish(false, "인증이 거절됐습니다(401). 설정에서 마이 힐스에 다시 로그인해 주세요.")
            } else {
                finish(false, "서버가 HTTP \(status)로 답했습니다. " + summary)
            }
        } catch {
            let text = Hills.describe(error)
            log.record(method: "PUT", url: request.url, result: "실패", detail: text)
            finish(false, text + " 호출이 전달됐는지는 알 수 없습니다.")
        }
    }

    private func finish(_ succeeded: Bool, _ text: String) {
        lastCall = CallResult(time: Date(), succeeded: succeeded, text: text)
    }

    /// 응답 본문의 모양을 요약한다. 짧은 상태 값과 key 이름만 쓴다.
    /// 숫자가 들어 있는 문장은 ID나 동·호수일 수 있으므로 가린다.
    private static func summarize(_ data: Data) -> String {
        guard !data.isEmpty else { return "본문 없음" }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return "JSON 객체가 아님 (\(data.count) bytes)"
        }
        var parts: [String] = []
        for key in ["status", "code", "error", "message"] {
            guard let value = root[key] else { continue }
            if value is NSNumber {
                parts.append(key + "=\(value)")
            } else if let text = value as? String {
                let isPlain = text.count <= 80 && !text.contains(where: { $0.isNumber })
                parts.append(key + "=" + (isPlain ? text : "(가림)"))
            }
        }
        parts.append("keys{" + root.keys.sorted().joined(separator: ",") + "}")
        return parts.joined(separator: " · ")
    }
}
