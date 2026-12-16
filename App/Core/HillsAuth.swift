import Foundation
import Security

/// 마이 힐스(현대건설) 쪽 주소와 값. 엘리베이터 호출은 HT 웹 API에 없어서 이쪽을 쓴다.
/// 모두 2026-12-16에 공식 앱의 요청을 한 번 관찰해서 얻었다. (관찰됨)
enum Hills {
    /// body와 query 없이 PUT. 층이나 동·호수를 보내지 않는다.
    static let elevatorURL = URL(string: "https://api.hdec-home.com/homenets/elevator")!
    /// AWS Cognito (서울 region).
    static let cognitoURL = URL(string: "https://cognito-idp.ap-northeast-2.amazonaws.com/")!
    /// 공식 앱의 Cognito app client ID. 계정과 무관한 앱 공통 값이고 secret이 아니다.
    static let cognitoClientID = "1os6hk1n2n3k42envqbsa3n2lo"

    /// HT 쪽 cookie와 섞이지 않게 cookie도 cache도 없는 session을 따로 쓴다.
    static func makeURLSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    static func describe(_ error: Error) -> String {
        guard let urlError = error as? URLError else {
            return "요청을 보내지 못했습니다."
        }
        switch urlError.code {
        case .timedOut:
            return "응답 시간이 초과됐습니다."
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
            return "인터넷에 연결돼 있지 않습니다."
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return "서버에 연결하지 못했습니다."
        case .secureConnectionFailed:
            return "보안 연결에 실패했습니다."
        default:
            return "네트워크 오류 (\(urlError.code.rawValue))"
        }
    }
}

/// 마이 힐스 로그인으로 받은 token. 비밀번호는 저장하지 않는다.
struct HillsTokens: Codable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    let signedInAt: Date
}

/// token을 iPhone Keychain에만 보관한다. 값은 기록하지 않고 화면에 보여 주지 않는다.
enum HillsTokenStore {
    private static let service = "local.homecontrol.myhills"
    private static let account = "tokens"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    static func save(_ tokens: HillsTokens) -> Bool {
        guard let data = try? JSONEncoder().encode(tokens) else {
            return false
        }
        _ = SecItemDelete(baseQuery as CFDictionary)
        var query = baseQuery
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    static func load() -> HillsTokens? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(HillsTokens.self, from: data)
    }

    static func delete() {
        _ = SecItemDelete(baseQuery as CFDictionary)
    }
}

enum HillsAuthError: Error {
    /// Cognito가 거절했다. ID·비밀번호가 틀렸거나 token이 더는 유효하지 않다.
    case rejected(type: String, message: String)
    /// 비밀번호 말고 다른 인증 단계를 요구한다. 이 앱은 그 단계를 다루지 않는다.
    case challenge(String)
    case network(String)
    case unexpected(String)

    var userMessage: String {
        switch self {
        case .rejected(let type, let message):
            return message.isEmpty ? "로그인이 거절됐습니다. (\(type))" : "로그인이 거절됐습니다. \(message)"
        case .challenge(let name):
            return "추가 인증 단계(\(name))가 필요해서 이 앱에서는 로그인할 수 없습니다."
        case .network(let text):
            return text
        case .unexpected(let text):
            return text
        }
    }
}

/// Cognito `InitiateAuth`를 부른다. 공개된 표준 API이고, 요청 모양은 AWS 문서 기준이다.
///
/// 지키는 것:
/// - 로그인은 사용자가 "로그인"을 누를 때 1회, 갱신은 호출 직전에 필요할 때 1회만 보낸다. 스스로 다시 보내지 않는다.
/// - 비밀번호와 token은 기록하지 않는다. 비밀번호는 요청 body에만 쓰고 버린다.
/// - `USER_PASSWORD_AUTH` 로그인은 이 앱에서 실제 계정으로 됐다. (확인됨, 2026-12-16)
///   `REFRESH_TOKEN_AUTH` 갱신은 아직 일어난 적이 없다. (미확인)
@MainActor
final class HillsAuth {
    private let urlSession: URLSession
    private let log: RequestLog

    init(urlSession: URLSession, log: RequestLog) {
        self.urlSession = urlSession
        self.log = log
    }

    func signIn(id: String, password: String) async throws -> HillsTokens {
        let result = try await initiateAuth(
            flow: "USER_PASSWORD_AUTH",
            parameters: ["USERNAME": id, "PASSWORD": password]
        )
        guard let refreshToken = result.refreshToken, !refreshToken.isEmpty else {
            throw HillsAuthError.unexpected("로그인 응답에 refresh token이 없습니다.")
        }
        let now = Date()
        return HillsTokens(
            accessToken: result.accessToken,
            refreshToken: refreshToken,
            expiresAt: now.addingTimeInterval(TimeInterval(result.expiresIn)),
            signedInAt: now
        )
    }

    /// 새 access token을 받는다. 응답에 새 refresh token이 없으면 쓰던 것을 그대로 둔다.
    func refresh(_ tokens: HillsTokens) async throws -> HillsTokens {
        let result = try await initiateAuth(
            flow: "REFRESH_TOKEN_AUTH",
            parameters: ["REFRESH_TOKEN": tokens.refreshToken]
        )
        var updated = tokens
        updated.accessToken = result.accessToken
        updated.expiresAt = Date().addingTimeInterval(TimeInterval(result.expiresIn))
        if let refreshToken = result.refreshToken, !refreshToken.isEmpty {
            updated.refreshToken = refreshToken
        }
        return updated
    }

    // MARK: - 요청

    private struct AuthResult {
        let accessToken: String
        let refreshToken: String?
        let expiresIn: Int
    }

    private func initiateAuth(flow: String, parameters: [String: String]) async throws -> AuthResult {
        let payload: [String: Any] = [
            "AuthFlow": flow,
            "ClientId": Hills.cognitoClientID,
            "AuthParameters": parameters
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            throw HillsAuthError.unexpected("요청을 만들지 못했습니다.")
        }

        var request = URLRequest(url: Hills.cognitoURL)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/x-amz-json-1.1", forHTTPHeaderField: "Content-Type")
        request.setValue("AWSCognitoIdentityProviderService.InitiateAuth", forHTTPHeaderField: "X-Amz-Target")

        let data: Data
        let status: Int
        do {
            let (replyData, response) = try await urlSession.data(for: request)
            data = replyData
            status = (response as? HTTPURLResponse)?.statusCode ?? 0
        } catch {
            let text = Hills.describe(error)
            log.record(method: "POST", url: request.url, result: "실패", detail: "Cognito \(flow) · \(text)")
            throw HillsAuthError.network(text)
        }

        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]

        guard (200..<300).contains(status) else {
            let type = Self.shortName(root["__type"] as? String)
            let message = (root["message"] as? String) ?? (root["Message"] as? String) ?? ""
            log.record(method: "POST", url: request.url, result: "HTTP \(status)", detail: "Cognito \(flow) · \(type)")
            if status == 400 && !type.isEmpty {
                throw HillsAuthError.rejected(type: type, message: String(message.prefix(120)))
            }
            throw HillsAuthError.unexpected("Cognito가 HTTP \(status)로 답했습니다.")
        }

        if let challenge = root["ChallengeName"] as? String, !challenge.isEmpty {
            let name = String(challenge.prefix(40))
            log.record(method: "POST", url: request.url, result: "HTTP \(status)", detail: "Cognito \(flow) · challenge \(name)")
            throw HillsAuthError.challenge(name)
        }

        guard let result = root["AuthenticationResult"] as? [String: Any],
              let accessToken = result["AccessToken"] as? String, !accessToken.isEmpty,
              let expiresIn = (result["ExpiresIn"] as? NSNumber)?.intValue, expiresIn > 0 else {
            log.record(method: "POST", url: request.url, result: "HTTP \(status)", detail: "Cognito \(flow) · token 없음")
            throw HillsAuthError.unexpected("로그인 응답 형식이 예상과 다릅니다.")
        }

        // 기기 추적이 켜진 pool이면 갱신에 기기 key가 필요할 수 있다. 다루지 않고, 있었다는 것만 기록한다.
        let hasDevice = result["NewDeviceMetadata"] != nil
        let detail = "Cognito \(flow) · 성공 · \(expiresIn)초" + (hasDevice ? " · 기기 정보 있음" : "")
        log.record(method: "POST", url: request.url, result: "HTTP \(status)", detail: detail)

        return AuthResult(
            accessToken: accessToken,
            refreshToken: result["RefreshToken"] as? String,
            expiresIn: expiresIn
        )
    }

    /// `com.amazonaws...#NotAuthorizedException` 같은 긴 이름에서 마지막 부분만 쓴다.
    private static func shortName(_ type: String?) -> String {
        guard let type = type else { return "" }
        let name = type.split(whereSeparator: { $0 == "#" || $0 == ":" }).last.map { String($0) } ?? ""
        return String(name.prefix(60))
    }
}
