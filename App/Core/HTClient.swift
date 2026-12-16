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

/// HT 웹 API를 부른다. 인증은 HTTPCookieStorage에 있는 cookie session이다. (문서 1장)
///
/// 지키는 것 (문서 6장):
/// - `/login`은 부르지 않는다. 비밀번호는 이 코드를 지나가지 않는다.
///   (자동 로그인도 HT 로그인 화면에 입력만 한다. LoginWebView.swift 참고)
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
        if let userAgent = session.userAgent {
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        }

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

        var triedSessionRefresh = false
        var triedDeviceTokenRefresh = false

        while true {
            let reply = try await perform(request)
            switch signal(for: reply) {
            case .ok:
                return reply
            case .loginRequired:
                throw expire()
            case .sessionExpired:
                guard !triedSessionRefresh else { throw expire() }
                triedSessionRefresh = true
                guard try await refreshOnce("/loginWithRefreshToken") else { throw expire() }
            case .deviceTokenExpired:
                guard !triedDeviceTokenRefresh else { throw expire() }
                triedDeviceTokenRefresh = true
                guard try await refreshOnce("/loginWithCtoCRefreshToken") else { throw expire() }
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

    private func expire() -> HTError {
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
