import Foundation
import WebKit

/// 로그인 상태와 cookie를 맡는다. 네트워크 요청은 보내지 않는다. (로그인 요청은 `HTClient.directLogin`이 보낸다)
/// cookie 값은 읽어서 옮기기만 하고, 기록하거나 따로 저장하지 않는다. 보관은 iOS의 cookie 저장소가 한다.
@MainActor
final class SessionStore: ObservableObject {
    /// 시작할 때 cookie 확인이 끝났는지.
    @Published private(set) var isReady = false
    /// true면 로그인 화면을 띄우고, API 호출을 막는다.
    @Published private(set) var needsLogin = true
    /// 로그인 화면 위에 보여 줄 안내.
    @Published private(set) var loginNotice: String?
    @Published private(set) var lastLogin: Date?
    /// WKWebView의 User-Agent. URLSession 요청에도 같은 값을 쓴다.
    private(set) var userAgent: String?

    /// Keychain에 자동 로그인용 정보가 저장돼 있는지.
    @Published private(set) var hasCredential = false
    /// true면 자동 로그인을 하지 않는다. 자동 제출이 성공으로 확인되지 않았거나, 사용자가 로그아웃한 경우다.
    @Published private(set) var autoLoginSuspended = false
    /// 자동 제출 뒤 로그인 화면은 벗어났지만, 그 뒤의 API 요청이 성공하는 것은 아직 못 본 상태.
    /// 이 동안에도 `autoLoginSuspended`는 true다. 저장하지 않으므로 앱을 끄면 멈춘 채로 남는다.
    @Published private(set) var autoLoginAwaitingProof = false
    private var lastAutoLogin: Date?
    /// 로그인이 끝날 때마다 1씩 는다. 로그인 전에 보낸 요청의 결과를 로그인 뒤의 것과 구분하는 데 쓴다.
    private(set) var loginGeneration = 0

    private enum Keys {
        static let userAgent = "userAgent"
        static let lastLogin = "lastLogin"
        /// 자동 로그인이 켜져 있는지. 값이 없으면 꺼진 것으로 본다.
        /// 앱을 지웠다 다시 설치하면 이 값은 사라지지만 Keychain의 값은 남을 수 있어서, 없을 때 안전한 쪽으로 둔다.
        static let autoLoginEnabled = "autoLoginEnabled"
    }

    private let defaults = UserDefaults.standard

    init() {
        userAgent = defaults.string(forKey: Keys.userAgent)
        lastLogin = defaults.object(forKey: Keys.lastLogin) as? Date
        loadAutoLoginState()
    }

    private func loadAutoLoginState() {
        hasCredential = CredentialStore.load() != nil
        autoLoginSuspended = !defaults.bool(forKey: Keys.autoLoginEnabled)
    }

    /// 앱을 켤 때 한 번. 저장된 cookie가 하나도 없으면 요청을 보내지 않고 바로 로그인 화면으로 간다.
    func bootstrap() async {
        guard !isReady else { return }
        // 화면이 뜬 지금은 iPhone이 잠겨 있지 않으므로 Keychain을 확실히 읽을 수 있다. 한 번 더 읽는다.
        loadAutoLoginState()
        if Self.storedCookies().isEmpty {
            await importWebCookies(replacing: false)
        }
        needsLogin = Self.storedCookies().isEmpty
        isReady = true
    }

    /// 로그인 화면에서 "완료"를 눌렀을 때, 또는 자동 로그인이 로그인 화면을 벗어났을 때(`automatic`).
    /// WKWebView의 cookie를 URLSession이 쓰는 저장소로 복사한다.
    func completeLogin(userAgent: String?, automatic: Bool = false) async {
        autoLoginAwaitingProof = false
        let count = await importWebCookies(replacing: true)
        guard count > 0 else {
            loginNotice = "저장된 cookie가 없습니다. 로그인을 끝낸 뒤에 완료를 눌러 주세요."
            return
        }
        if let userAgent = userAgent, !userAgent.isEmpty {
            self.userAgent = userAgent
            defaults.set(userAgent, forKey: Keys.userAgent)
        }
        finishLogin(automatic: automatic)
    }

    /// 직접 로그인(`HTClient.directLogin`)이 끝났을 때. cookie는 URLSession이 이미 저장소에 넣어 두었다.
    func completeDirectLogin(automatic: Bool) {
        finishLogin(automatic: automatic)
    }

    private func finishLogin(automatic: Bool) {
        let now = Date()
        lastLogin = now
        defaults.set(now, forKey: Keys.lastLogin)
        loginNotice = nil
        // 자동 로그인이었다면 다음 API 요청의 성공을 증거로 기다린다. 화면이 바뀌기 전에 정해 둔다.
        autoLoginAwaitingProof = automatic && autoLoginSuspended
        loginGeneration += 1
        needsLogin = false
    }

    /// 사용자가 설정에서 "다시 로그인"을 눌렀을 때.
    func requestLogin() {
        autoLoginAwaitingProof = false
        loginNotice = nil
        needsLogin = true
    }

    /// 서버가 session 만료를 알렸고 갱신도 실패했을 때. (HTClient가 부른다)
    func sessionDidExpire() {
        // 자동 로그인 직후였다면 증거를 얻지 못한 것이다. 자동 로그인은 멈춘 채로 둔다.
        autoLoginAwaitingProof = false
        let justLoggedIn = lastLogin.map { Date().timeIntervalSince($0) < 60 } ?? false
        loginNotice = justLoggedIn
            ? "로그인 직후의 요청이 거절됐습니다. 다시 로그인해 주세요."
            : "로그인이 풀렸습니다. 다시 로그인해 주세요."
        needsLogin = true
    }

    // MARK: - 자동 로그인 (2026-12-16 사용자 결정)
    //
    // session은 한동안 요청이 없으면 만료된다. (관찰됨) 그때 저장된 ID와 비밀번호로 로그인 요청을
    // 한 번 보낸다. (직접 로그인. 대비용인 웹 화면에서는 대신 입력하고 버튼을 한 번 누른다)
    // 5회 실패 잠금을 피하려고 다음을 지킨다.
    // - 자동 제출은 만료 한 번에 1회뿐이다. 다시 시도하지 않는다.
    // - 제출 직전에 자동 로그인을 멈춰 둔다. 다시 켜는 조건은 둘 다다:
    //   로그인이 끝났고, 그 뒤 첫 API 요청이 성공했다. (저장된 정보가 맞다는 증거)
    //   하나라도 확인되지 않으면 사용자가 설정에서 다시 켤 때까지 멈춘 채로 둔다.
    // - 직전 60초 안에 자동 로그인을 했으면 또 하지 않는다. (반복 방지)

    private var mayAutoLogin: Bool {
        guard hasCredential, !autoLoginSuspended else { return false }
        if let last = lastAutoLogin, Date().timeIntervalSince(last) < 60 {
            return false
        }
        return true
    }

    /// 지금 자동 로그인을 해도 되면 저장된 정보를 돌려준다.
    func credentialForAutoLogin() -> LoginCredential? {
        mayAutoLogin ? CredentialStore.load() : nil
    }

    /// 로그인 버튼을 자동으로 누르기 직전에 부른다. false면 누르면 안 된다.
    /// 허용 여부 확인과 멈춤 표시를 한 번에 하므로, 다시 켜지기 전에는 두 번 true가 되지 않는다.
    func autoLoginWillSubmit() -> Bool {
        guard mayAutoLogin else { return false }
        lastAutoLogin = Date()
        setAutoLoginSuspended(true)
        return true
    }

    /// 버튼을 누르지 않고 끝났을 때. 실패 횟수와 무관하므로 멈춤을 푼다.
    func autoLoginDidNotSubmit() {
        setAutoLoginSuspended(false)
    }

    /// 인증이 필요한 API 요청이 성공했을 때. (HTClient가 부른다)
    /// 자동 로그인 뒤의 첫 성공이면 저장된 정보가 맞다는 증거이므로 자동 로그인을 다시 켠다.
    /// `generation`은 그 요청을 보내기 시작할 때의 `loginGeneration`이다. 로그인 전에 보낸 요청은 증거가 아니다.
    func authenticatedRequestDidSucceed(loginGeneration generation: Int) {
        guard autoLoginAwaitingProof, generation == loginGeneration else { return }
        setAutoLoginSuspended(false)
    }

    /// 설정에서 로그인 정보를 저장할 때. Keychain에 못 쓰면 false.
    func saveCredential(id: String, password: String) -> Bool {
        guard CredentialStore.save(LoginCredential(id: id, password: password)) else {
            return false
        }
        hasCredential = true
        setAutoLoginSuspended(false)
        return true
    }

    /// 저장한 정보를 지운다. 자동 로그인은 꺼 둔다. 켜는 것은 저장과 "다시 켜기"뿐이다.
    func deleteCredential() {
        CredentialStore.delete()
        hasCredential = false
        setAutoLoginSuspended(true)
    }

    /// 설정에서 "다시 켜기"를 눌렀을 때.
    func resumeAutoLogin() {
        setAutoLoginSuspended(false)
    }

    private func setAutoLoginSuspended(_ suspended: Bool) {
        autoLoginAwaitingProof = false
        autoLoginSuspended = suspended
        defaults.set(!suspended, forKey: Keys.autoLoginEnabled)
    }

    /// 이 기기에 있는 cookie와 웹 데이터를 지운다. 서버에는 요청을 보내지 않는다.
    /// 로그아웃한 뒤 곧바로 다시 로그인되지 않게 자동 로그인도 멈춘다.
    func logout() async {
        setAutoLoginSuspended(true)
        let storage = HTTPCookieStorage.shared
        for cookie in Self.storedCookies() {
            storage.deleteCookie(cookie)
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            WKWebsiteDataStore.default().removeData(
                ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                modifiedSince: Date.distantPast
            ) {
                continuation.resume()
            }
        }
        loginNotice = nil
        needsLogin = true
    }

    // MARK: - cookie

    private static func isHTCookie(_ cookie: HTTPCookie) -> Bool {
        let domain = cookie.domain.lowercased()
        return domain == HT.cookieDomain || domain.hasSuffix("." + HT.cookieDomain)
    }

    private static func storedCookies() -> [HTTPCookie] {
        (HTTPCookieStorage.shared.cookies ?? []).filter(isHTCookie)
    }

    /// WKWebView 쪽 cookie를 가져온다. 가져온 개수를 돌려준다.
    @discardableResult
    private func importWebCookies(replacing: Bool) async -> Int {
        let all: [HTTPCookie] = await withCheckedContinuation { (continuation: CheckedContinuation<[HTTPCookie], Never>) in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
        let cookies = all.filter(Self.isHTCookie)
        guard !cookies.isEmpty else { return 0 }

        let storage = HTTPCookieStorage.shared
        if replacing {
            for cookie in Self.storedCookies() {
                storage.deleteCookie(cookie)
            }
        }
        for cookie in cookies {
            storage.setCookie(cookie)
        }
        return cookies.count
    }
}
