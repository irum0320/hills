import Foundation

enum HTError: Error {
    /// 로그인이 풀렸다. 로그인 화면으로 넘어간다.
    case sessionExpired
    /// 화면이 닫히면서 요청이 취소됐다.
    case cancelled
    case network(String)
    case http(Int)
    case api(code: String, message: String)
    case unexpectedResponse

    /// 화면에 보여 줄 문장. 따로 알릴 필요가 없으면 nil.
    var userMessage: String? {
        switch self {
        case .sessionExpired, .cancelled:
            return nil
        case .network(let text):
            return text
        case .http(let status):
            return "서버가 HTTP \(status)로 답했습니다."
        case .api(let code, let message):
            return "서버 오류 \(code) \(message)".trimmingCharacters(in: .whitespaces)
        case .unexpectedResponse:
            return "응답 형식이 예상과 다릅니다. 로그인이 풀렸을 수 있습니다."
        }
    }
}

/// 직접 로그인이 실패한 까닭. 자동 로그인을 다시 해도 되는지가 종류마다 다르다.
enum DirectLoginError: Error {
    /// 로그인 요청이 서버에 닿지 않았다. 실패 횟수와 무관하다.
    case notSent(String)
    /// 서버가 로그인을 거절했다. 104는 ID·비밀번호 불일치, 107은 권한 없음, 108은 횟수 초과. (코드 기준, 문서 2장)
    case rejected(code: String, failCount: String?)
    /// 로그인 요청의 결과를 알 수 없다. 실패 횟수가 올랐을 수도 있다.
    case uncertain(String)
    /// 로그인은 됐지만 그 뒤 단계(세대 확인, 기기 token 발급)를 끝내지 못했다.
    case incomplete(String)

    var userMessage: String {
        switch self {
        case .notSent(let text), .uncertain(let text):
            return text
        case .incomplete(let text):
            return text + " HT 웹 화면으로 로그인해 주세요."
        case .rejected(let code, let failCount):
            switch code {
            case "104":
                let count = failCount.map { " [\($0)/5]" } ?? ""
                return "ID 또는 비밀번호가 맞지 않습니다." + count + " 5회 틀리면 계정이 잠깁니다."
            case "108":
                return "시도 횟수를 넘었습니다. 계정이 잠겼을 수 있습니다. (108)"
            default:
                return "서버가 로그인을 거절했습니다. (\(code))"
            }
        }
    }
}

/// HT 웹 API를 부른다. 인증은 HTTPCookieStorage에 있는 cookie session이다. (문서 1장)
///
/// 지키는 것 (문서 6장):
/// - `/login`은 `directLogin` 한 곳에서만, 호출 한 번에 1회 보낸다. 스스로 다시 보내지 않는다.
///   (2026-12-16 사용자 결정으로 WebView 대신 직접 로그인한다. 비밀번호는 암호화해서 요청 body에만 쓴다.)
/// - 요청을 스스로 다시 보내지 않는다. 예외는 갱신에 성공한 직후 원래 요청을 다시 보내는 것뿐이다.
/// - 갱신 endpoint는 요청 하나에 종류별로 최대 1회만 부른다. 갱신은 두 종류(session, 기기 token)이므로
///   원래 요청은 많아야 세 번 나간다.
/// - cookie와 기기 ID는 기록하지 않는다.
@MainActor
final class HTClient {
    private let session: SessionStore
    private let log: RequestLog
    private let urlSession: URLSession
    private var refreshTasks: [String: Task<Bool, Error>] = [:]

    init(session: SessionStore, log: RequestLog) {
        self.session = session
        self.log = log

        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = HTTPCookieStorage.shared
        configuration.httpShouldSetCookies = true
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.waitsForConnectivity = false
        urlSession = URLSession(configuration: configuration)
    }

    // MARK: - 기기 API

    /// 한 종류의 기기 목록과 상태를 요청 한 번으로 읽는다. (확인됨, 문서 4.1절)
    func devices(of kind: DeviceKind) async throws -> [Device] {
        let request = try makeRequest("GET", path: "/proxy/ctoc/devices", query: [
            URLQueryItem(name: "deviceType", value: kind.deviceType),
            URLQueryItem(name: "includeStatus", value: "true")
        ])
        let generation = session.loginGeneration
        let reply = try await send(request)
        try validate(reply, allowEmptyBody: false)
        let envelope = try? JSONDecoder().decode(DataEnvelope<DeviceListPayload>.self, from: reply.data)
        guard let payload = envelope?.data else {
            throw HTError.unexpectedResponse
        }
        session.authenticatedRequestDidSucceed(loginGeneration: generation)
        return payload.deviceList.filter { $0.deviceType == kind.deviceType && Self.isSafeID($0.id) }
    }

    /// 기기 1개의 상태. (확인됨, 문서 4.3절)
    func status(kind: DeviceKind, deviceID: String) async throws -> [StatusItem] {
        let request = try makeRequest("GET", path: "/proxy/ctoc/\(kind.urlName)/\(deviceID)")
        let generation = session.loginGeneration
        let reply = try await send(request)
        try validate(reply, allowEmptyBody: false)
        let envelope = try? JSONDecoder().decode(DataEnvelope<DeviceStatusPayload>.self, from: reply.data)
        guard let payload = envelope?.data else {
            throw HTError.unexpectedResponse
        }
        session.authenticatedRequestDidSucceed(loginGeneration: generation)
        return payload.statusList
    }

    /// 제어 PUT 1회. 응답에 `statusList`가 있으면 돌려주고, 없으면 빈 배열이다.
    /// body 모양은 코드 기준이고, PUT 응답 본문은 본 적이 없어서 느슨하게 읽는다. (문서 4.4절)
    func control(kind: DeviceKind, deviceID: String, command: String, value: String) async throws -> [StatusItem] {
        let urlName = kind.controlURLName(command: command, value: value)
        let body = ControlBody(commandList: [ControlBody.Item(command: command, value: value)])
        let request = try makeRequest(
            "PUT",
            path: "/proxy/ctoc/\(urlName)/\(deviceID)",
            body: try JSONEncoder().encode(body)
        )
        let generation = session.loginGeneration
        let reply = try await send(request)
        try validate(reply, allowEmptyBody: true)
        if reply.header != nil {
            // 본문이 비어 있는 성공은 로그인의 증거로 치지 않는다.
            session.authenticatedRequestDidSucceed(loginGeneration: generation)
        }
        let envelope = try? JSONDecoder().decode(DataEnvelope<DeviceStatusPayload>.self, from: reply.data)
        return envelope?.data?.statusList ?? []
    }

    // MARK: - 직접 로그인 (2026-12-16 사용자 결정)

    /// HT 로그인 page 없이 로그인한다. 웹이 하는 순서를 그대로 따른다. (코드 기준, 공개 JS에서 읽음)
    ///   1. POST `/login`: 암호화한 ID와 비밀번호. `rememberMe`는 웹의 "로그인 상태 유지"를 켠 값이다.
    ///   2. GET 세대 목록: 승인된 세대가 하나일 때만 계속한다.
    ///   3. POST `/getctoctoken`: 그 세대의 기기 API token 발급.
    /// 요청은 단계마다 1회씩이고 스스로 다시 보내지 않는다.
    /// 세대 값(단지 ID, 동, 호)은 응답에서 읽어 다음 요청에 넘기기만 하고, 기록하거나 저장하지 않는다.
    func directLogin(id: String, password: String) async throws {
        // 암호화가 틀리면 서버는 비밀번호가 틀린 것으로 센다. 미리 계산한 답과 맞을 때만 보낸다.
        guard HTCrypto.selfTest(),
              let encryptedID = HTCrypto.encrypt(id),
              let encryptedPassword = HTCrypto.encrypt(password),
              let loginBody = Self.json(["id": encryptedID, "password": encryptedPassword, "rememberMe": true]) else {
            throw DirectLoginError.notSent("암호화 점검에 실패해 로그인 요청을 보내지 않았습니다.")
        }

        let loginRequest: URLRequest
        do {
            loginRequest = try makeRequest("POST", path: HT.loginPath, body: loginBody)
        } catch {
            throw DirectLoginError.notSent("로그인 요청을 만들지 못했습니다.")
        }
        let login = try await performDirect(loginRequest, isLoginRequest: true)
        guard (200..<300).contains(login.status), login.header?.isFailure != true else {
            let code = login.header?.code ?? ""
            if ["104", "107", "108"].contains(code) {
                throw DirectLoginError.rejected(code: code, failCount: Self.failCount(in: login.data))
            }
            let detail = code.isEmpty ? "" : ", 코드 \(code)"
            throw DirectLoginError.uncertain("로그인 요청에 서버가 HTTP \(login.status)\(detail)로 답했습니다.")
        }

        guard let householdRequest = try? makeRequest("GET", path: "/proxy/bearer/api/v1/user/danji/household") else {
            throw DirectLoginError.incomplete("로그인은 됐지만 세대 목록 요청을 만들지 못했습니다.")
        }
        let household = try await performDirect(householdRequest, isLoginRequest: false)
        guard (200..<300).contains(household.status),
              let root = (try? JSONSerialization.jsonObject(with: household.data)) as? [String: Any],
              let result = root["resultData"] as? [String: Any],
              let list = result["danjiList"] as? [[String: Any]] else {
            throw DirectLoginError.incomplete("로그인은 됐지만 세대 목록을 읽지 못했습니다. (HTTP \(household.status))")
        }
        let approved = list.filter { ($0["isApproved"] as? Bool) == true }
        guard approved.count == 1,
              let siteID = approved[0]["siteId"], !(siteID is NSNull),
              let dong = approved[0]["dong"], !(dong is NSNull),
              let ho = approved[0]["ho"], !(ho is NSNull) else {
            throw DirectLoginError.incomplete("로그인은 됐지만 승인된 세대가 하나가 아니어서 세대를 고르지 못했습니다.")
        }

        // 웹이 보내는 것과 같은 모양이다. `clientId`와 빈 `uuid`도 웹의 값 그대로다.
        guard let tokenBody = Self.json(["siteId": siteID, "dong": dong, "ho": ho, "clientId": "HT-WEB", "uuid": ""]),
              let tokenRequest = try? makeRequest("POST", path: "/getctoctoken", body: tokenBody) else {
            throw DirectLoginError.incomplete("로그인은 됐지만 기기 token 요청을 만들지 못했습니다.")
        }
        let token = try await performDirect(tokenRequest, isLoginRequest: false)
        guard (200..<300).contains(token.status), token.header?.isFailure != true else {
            throw DirectLoginError.incomplete("로그인은 됐지만 기기 token을 받지 못했습니다. (HTTP \(token.status))")
        }
    }

    /// 요청이 서버에 닿기 전에 실패한 것이 분명한 오류. 이때는 실패 횟수가 오르지 않는다.
    private static let neverSentCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed
    ]

    /// 직접 로그인의 요청 하나를 보낸다. 다시 보내지 않고, 인증 갱신도 하지 않는다.
    private func performDirect(_ request: URLRequest, isLoginRequest: Bool) async throws -> Reply {
        let method = request.httpMethod ?? "GET"
        let reply: Reply
        let answeredPath: String?
        do {
            let (data, response) = try await urlSession.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            let header = try? JSONDecoder().decode(ResponseHeader.self, from: data)
            // 서버가 쓴 문장(`resultMessage`)은 ID를 담을 수 있어서 기록하지 않는다. 상태와 코드만 남긴다.
            let code = header?.code ?? ""
            log.record(
                method: method,
                url: request.url,
                result: "HTTP \(http.statusCode)",
                detail: code.isEmpty ? "직접 로그인 단계" : "직접 로그인 단계 · 코드 \(code)"
            )
            reply = Reply(status: http.statusCode, data: data, header: header)
            answeredPath = http.url?.path
        } catch {
            let text = Self.describe(error)
            log.record(method: method, url: request.url, result: "실패", detail: text)
            guard isLoginRequest else {
                throw DirectLoginError.incomplete("로그인 뒤 단계에서 실패했습니다. " + text)
            }
            if let urlError = error as? URLError, Self.neverSentCodes.contains(urlError.code) {
                throw DirectLoginError.notSent(text)
            }
            throw DirectLoginError.uncertain(text + " 로그인 요청이 전달됐는지는 알 수 없습니다.")
        }
        // URLSession은 redirect를 스스로 따라간다. 다른 주소의 응답이면 이 요청의 결과로 믿지 않는다.
        guard answeredPath == request.url?.path else {
            if isLoginRequest {
                throw DirectLoginError.uncertain("로그인 요청이 다른 주소로 넘겨졌습니다. 결과를 알 수 없습니다.")
            }
            throw DirectLoginError.incomplete("로그인 뒤 단계의 요청이 다른 주소로 넘겨졌습니다.")
        }
        return reply
    }

    private static func json(_ object: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object)
    }

    /// 로그인 실패 응답의 `resultData.loginFailCount`. 웹은 이것을 `[n/5]`로 보여 준다. (코드 기준)
    private static func failCount(in data: Data) -> String? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let result = root["resultData"] as? [String: Any],
              let count = result["loginFailCount"] else {
            return nil
        }
        if let number = count as? NSNumber {
            return number.stringValue
        }
        return count as? String
    }

    // MARK: - 요청 만들기

    private func makeRequest(
        _ method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil
    ) throws -> URLRequest {
        guard var components = URLComponents(url: HT.baseURL, resolvingAgainstBaseURL: false) else {
            throw HTError.unexpectedResponse
        }
        components.path = path
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else {
            throw HTError.unexpectedResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        // WebView 로그인을 한 번도 안 한 설치에는 저장된 값이 없다. 그때는 iPhone의 WebView와 같은 모양의 값을 쓴다.
        request.setValue(session.userAgent ?? HT.fallbackUserAgent, forHTTPHeaderField: "User-Agent")

        if method != "GET" {
            // PUT과 POST의 header는 문서에서 직접 보지 못했다. 브라우저(axios)가 보내는 것과 같게 맞춘다. (추측)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(HT.origin, forHTTPHeaderField: "Origin")
            request.setValue(HT.origin + "/", forHTTPHeaderField: "Referer")
            let cookies = HTTPCookieStorage.shared.cookies(for: HT.baseURL) ?? []
            if let token = cookies.first(where: { $0.name == "XSRF-TOKEN" })?.value {
                request.setValue(token.removingPercentEncoding ?? token, forHTTPHeaderField: "X-XSRF-TOKEN")
            }
            request.httpBody = body
        }
        return request
    }

    /// 경로에 넣어도 되는 ID만 받는다. 목록 API가 준 값을 그대로 쓰되 글자 종류만 확인한다.
    private static func isSafeID(_ id: String) -> Bool {
        !id.isEmpty && id.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_")
        }
    }

    // MARK: - 보내기와 session 만료 처리

    private struct Reply {
        let status: Int
        let data: Data
        let header: ResponseHeader?
    }

    private enum AuthSignal {
        case ok
        /// HTTP 401. session 갱신을 1회 시도한다. (401은 관찰됨, 갱신은 코드 기준)
        case sessionExpired
        /// resultCode 704, 705. 기기 API token 갱신을 1회 시도한다. (코드 기준)
        case deviceTokenExpired
        /// resultCode 701, 706, 109. 웹은 바로 로그인 화면으로 간다. (코드 기준)
        case loginRequired
    }

    /// 요청을 보내고, 인증 문제면 갱신을 종류별로 최대 1회 시도한 뒤 원래 요청을 1회 다시 보낸다.
    private func send(_ request: URLRequest) async throws -> Reply {
        // 로그인 화면이 떠 있는 동안에는 네트워크로 나가지 않는다.
        guard !session.needsLogin else {
            throw HTError.sessionExpired
        }

        // 이 요청을 보내기 시작할 때의 로그인. 그 사이 새로 로그인했다면 이 요청의 만료로 로그인 화면을 띄우지 않는다.
        let generation = session.loginGeneration
        var triedSessionRefresh = false
        var triedDeviceTokenRefresh = false

        while true {
            let reply = try await perform(request)
            switch signal(for: reply) {
            case .ok:
                return reply
            case .loginRequired:
                throw expire(generation)
            case .sessionExpired:
                guard !triedSessionRefresh else { throw expire(generation) }
                triedSessionRefresh = true
                guard try await refreshOnce("/loginWithRefreshToken") else { throw expire(generation) }
            case .deviceTokenExpired:
                guard !triedDeviceTokenRefresh else { throw expire(generation) }
                triedDeviceTokenRefresh = true
                guard try await refreshOnce("/loginWithCtoCRefreshToken") else { throw expire(generation) }
            }
        }
    }

    private func signal(for reply: Reply) -> AuthSignal {
        let code = reply.header?.code ?? ""
        if code == "704" || code == "705" {
            return .deviceTokenExpired
        }
        if code == "701" || code == "706" || code == "109" {
            return .loginRequired
        }
        if reply.status == 401 {
            return .sessionExpired
        }
        return .ok
    }

    private func expire(_ generation: Int) -> HTError {
        guard generation == session.loginGeneration else {
            return .sessionExpired
        }
        session.sessionDidExpire()
        return .sessionExpired
    }

    /// 같은 갱신이 이미 진행 중이면 그 결과를 같이 기다린다. 동시에 두 번 부르지 않는다.
    private func refreshOnce(_ path: String) async throws -> Bool {
        if let running = refreshTasks[path] {
            return try await running.value
        }
        let task = Task { try await self.refresh(path) }
        refreshTasks[path] = task
        defer { refreshTasks[path] = nil }
        return try await task.value
    }

    /// 갱신 endpoint를 한 번 부른다. body는 `{}`이고 비밀번호를 보내지 않는다. (코드 기준, 문서 2장)
    private func refresh(_ path: String) async throws -> Bool {
        let request = try makeRequest("POST", path: path, body: Data("{}".utf8))
        let reply = try await perform(request)
        guard (200..<300).contains(reply.status), signal(for: reply) == .ok else {
            return false
        }
        if reply.header?.isFailure == true {
            return false
        }
        let envelope = try? JSONDecoder().decode(DataEnvelope<RefreshPayload>.self, from: reply.data)
        if envelope?.data?.loggedOut == true {
            return false
        }
        return true
    }

    /// 요청을 한 번 보낸다. 다시 보내지 않는다.
    private func perform(_ request: URLRequest) async throws -> Reply {
        let method = request.httpMethod ?? "GET"
        do {
            let (data, response) = try await urlSession.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw HTError.unexpectedResponse
            }
            let header = try? JSONDecoder().decode(ResponseHeader.self, from: data)
            log.record(
                method: method,
                url: request.url,
                result: "HTTP \(http.statusCode)",
                detail: RequestLog.describe(data)
            )
            return Reply(status: http.statusCode, data: data, header: header)
        } catch let error as HTError {
            throw error
        } catch is CancellationError {
            throw HTError.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw HTError.cancelled
        } catch {
            let text = Self.describe(error)
            log.record(method: method, url: request.url, result: "실패", detail: text)
            throw HTError.network(text)
        }
    }

    private func validate(_ reply: Reply, allowEmptyBody: Bool) throws {
        guard (200..<300).contains(reply.status) else {
            if let header = reply.header, !header.code.isEmpty {
                throw HTError.api(code: header.code, message: header.resultMessage)
            }
            throw HTError.http(reply.status)
        }
        guard let header = reply.header else {
            // 200인데 JSON이 아니면(예: 로그인 page의 HTML) 성공으로 보지 않는다.
            if allowEmptyBody && reply.data.isEmpty {
                return
            }
            throw HTError.unexpectedResponse
        }
        if header.isFailure {
            throw HTError.api(code: header.code, message: header.resultMessage)
        }
    }

    /// 주소가 들어가지 않는 짧은 문장으로 바꾼다.
    private static func describe(_ error: Error) -> String {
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
