import SwiftUI
import WebKit

// HT 웹 화면을 그대로 띄워서 하는 로그인. (문서 2장의 권장 방식)
// 2026-12-16부터는 직접 로그인(`LoginGate`, `HTClient.directLogin`)이 기본이고, 이 화면은 그것이 안 될 때의 대비용이다.
// 이 화면에서는 암호화와 `/login` 전송을 HT 웹 page의 코드가 한다.
// 로그인이 끝나면 cookie만 SessionStore가 복사한다.
//
// 자동 로그인 (2026-12-16 사용자 결정):
// 사용자가 Keychain에 저장해 둔 ID와 비밀번호를 로그인 화면의 입력란에 넣고 로그인 버튼을 한 번 누른다.
// 사용자가 직접 입력하는 값은 읽거나 가로채지 않는다.

/// 자동 입력의 결과.
enum AutoSubmitOutcome {
    /// 로그인 버튼을 눌렀다.
    case submitted
    /// 눌렀는지 알 수 없다. (script가 중간에 끊긴 경우)
    case uncertain
    /// 누르지 않았다. 이유를 담는다.
    case skipped(String)
}

/// script의 답과 시간 제한 중 먼저 온 쪽이 continuation을 한 번만 이어 준다.
@MainActor
private final class ScriptWaiter {
    private var continuation: CheckedContinuation<String?, Never>?

    init(_ continuation: CheckedContinuation<String?, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: String?) {
        guard let continuation = continuation else { return }
        self.continuation = nil
        continuation.resume(returning: value)
    }
}

/// 로그인 화면의 WKWebView와 그 상태.
@MainActor
final class LoginWebModel: NSObject, ObservableObject {
    /// 웹 page가 띄운 alert 또는 confirm 창.
    struct Dialog: Identifiable {
        let id = UUID()
        let message: String
        let isConfirm: Bool
        let respond: @MainActor (Bool) -> Void
    }

    let webView: WKWebView

    @Published private(set) var isLoading = false
    @Published private(set) var loadError: String?
    @Published private(set) var dialog: Dialog?

    private let startURL: URL
    private var hasStarted = false

    init(startURL: URL) {
        self.startURL = startURL
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore.default()
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
    }

    /// 로그인 화면이 뜰 때 한 번만 page를 연다.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        webView.load(URLRequest(url: startURL))
    }

    func reload() {
        if webView.url == nil {
            webView.load(URLRequest(url: startURL))
        } else {
            webView.reload()
        }
    }

    /// URLSession 요청에도 같은 User-Agent를 쓰기 위해 읽는다.
    func userAgent() async -> String? {
        await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            webView.evaluateJavaScript("navigator.userAgent") { value, _ in
                continuation.resume(returning: value as? String)
            }
        }
    }

    /// 웹 page의 창에 답한다. WebKit의 completion handler는 반드시 한 번 불러야 한다.
    func answer(_ accepted: Bool) {
        guard let current = dialog else { return }
        dialog = nil
        current.respond(accepted)
    }

    private func show(_ next: Dialog) {
        answer(false)
        dialog = next
    }

    private func finishLoading(with error: Error?) {
        isLoading = false
        guard let error = error else { return }
        let nsError = error as NSError
        // 다른 page로 넘어가면서 취소된 것은 오류가 아니다.
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        loadError = "page를 열지 못했습니다. (\(nsError.code))"
    }

    // MARK: - 자동 로그인
    //
    // 아래의 기다림은 화면의 주소와 입력란만 본다. 서버로 요청을 보내지 않는다.

    private static let pause: UInt64 = 250_000_000
    /// script의 답을 기다리는 한도. 넘으면 답이 없는 것으로 다룬다.
    private static let scriptTimeout: UInt64 = 5_000_000_000
    /// script가 "누르지 않았다"고 알려 주는 답. 이 밖의 답은 눌렀을 수 있는 것으로 다룬다.
    private static let skipCodes: Set<String> = [
        "no-password-field", "no-id-field", "fill-failed", "no-button", "button-disabled"
    ]

    private var currentPath: String {
        webView.url?.path ?? ""
    }

    /// `/login`으로 시작하는 경로는 모두 로그인 화면으로 본다. (벗어났다고 잘못 판단하지 않게 넓게 잡는다)
    private var isOnLoginPage: Bool {
        currentPath.hasPrefix(HT.loginPath)
    }

    /// 로그인 입력란이 보일 때까지 기다린다. 이미 로그인된 화면이거나 시간이 지나면 false.
    func waitForLoginForm(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if Task.isCancelled {
                return false
            }
            if !webView.isLoading && isOnLoginPage {
                if await hasPasswordField() {
                    return true
                }
            }
            try? await Task.sleep(nanoseconds: Self.pause)
        }
        return false
    }

    /// 로그인 화면을 벗어날 때까지 기다린다. 벗어나면 true.
    func waitUntilLeavesLogin(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if Task.isCancelled {
                return false
            }
            if hasLeftLogin {
                return true
            }
            try? await Task.sleep(nanoseconds: Self.pause)
        }
        return hasLeftLogin
    }

    /// 로그인 뒤 웹이 세대 선택과 기기 token 발급을 끝낼 시간을 준다.
    /// 끝나는 시점을 알 방법이 없어서 page load가 끝난 뒤 잠깐 기다린다. (추측)
    func waitForPageToSettle() async {
        var checks = 0
        while webView.isLoading && checks < 20 && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: Self.pause)
            checks += 1
        }
        try? await Task.sleep(nanoseconds: 2_500_000_000)
    }

    /// 주소를 아직 모를 때는 벗어났다고 보지 않는다.
    private var hasLeftLogin: Bool {
        !currentPath.isEmpty && !isOnLoginPage
    }

    private func hasPasswordField() async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            webView.evaluateJavaScript("document.querySelector('input[type=password]') !== null") { value, _ in
                continuation.resume(returning: (value as? Bool) ?? false)
            }
        }
    }

    /// 저장된 ID와 비밀번호를 입력란에 넣고 로그인 버튼을 한 번 누른다.
    /// 값은 JS 인자로만 넘기고, page와 분리된 content world에서 실행한다. 기록하지 않는다.
    func fillAndSubmit(_ credential: LoginCredential) async -> AutoSubmitOutcome {
        let answer = await runIsolatedScript(
            Self.submitScript,
            arguments: ["userId": credential.id, "userPassword": credential.password]
        )
        guard let code = answer else {
            // 답을 받지 못했다. 눌렀을 수도 있다.
            return .uncertain
        }
        if code == "submitted" {
            return .submitted
        }
        return Self.skipCodes.contains(code) ? .skipped(code) : .uncertain
    }

    /// 자동 로그인이 확인되지 않았을 때 비밀번호 칸을 비운다.
    /// 틀렸을 수 있는 값을 사용자가 그대로 다시 내지 않게 하려는 것이다.
    func clearPasswordField() async {
        _ = await runIsolatedScript(Self.clearScript, arguments: [:])
    }

    /// page와 분리된 content world에서 script를 실행하고 그 답(문자열)을 돌려준다.
    /// 오류가 났거나 `scriptTimeout` 안에 답이 없으면 nil이다. (실행 중에 page가 바뀌면 답이 오지 않을 수 있다)
    private func runIsolatedScript(_ body: String, arguments: [String: Any]) async -> String? {
        await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            let waiter = ScriptWaiter(continuation)
            webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .defaultClient) { result in
                switch result {
                case .success(let value):
                    waiter.resume((value as? String) ?? "no-result")
                case .failure:
                    waiter.resume(nil)
                }
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: LoginWebModel.scriptTimeout)
                waiter.resume(nil)
            }
        }
    }

    /// 로그인 화면의 구조 (관찰됨, 2026-12-16): 아이디 text 입력란, password 입력란, 언어 선택용 react-select 입력란,
    /// `type=submit`인 로그인 버튼. `<form>`은 없다.
    /// 값이 입력란에 그대로 남아 있고 로그인 버튼이 하나로 정해질 때만 누른다. 누르지 않은 경우에는 이유를 돌려준다.
    private static let submitScript = """
    const password = document.querySelector('input[type=password]');
    if (!password) { return 'no-password-field'; }
    const texts = Array.from(document.querySelectorAll('input')).filter(function (el) {
        const type = (el.type || 'text').toLowerCase();
        const isText = type === 'text' || type === 'email' || type === 'tel';
        const isSelect = (el.id || '').indexOf('react-select') === 0;
        return isText && !isSelect && el !== password;
    });
    const before = texts.filter(function (el) {
        return (el.compareDocumentPosition(password) & Node.DOCUMENT_POSITION_FOLLOWING) !== 0;
    });
    const user = before.length > 0 ? before[before.length - 1] : texts[0];
    if (!user) { return 'no-id-field'; }
    const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
    function fill(el, value) {
        el.focus();
        setter.call(el, value);
        el.dispatchEvent(new Event('input', { bubbles: true }));
        el.dispatchEvent(new Event('change', { bubbles: true }));
    }
    fill(user, userId);
    fill(password, userPassword);
    await new Promise(function (resolve) { setTimeout(resolve, 200); });
    if (!user.isConnected || !password.isConnected) { return 'fill-failed'; }
    if (user.value !== userId || password.value !== userPassword) { return 'fill-failed'; }
    const submits = Array.from(document.querySelectorAll('button')).filter(function (el) {
        return el.type === 'submit';
    });
    const marked = submits.filter(function (el) {
        return el.getAttribute('type') === 'submit';
    });
    const button = submits.length === 1 ? submits[0] : (marked.length === 1 ? marked[0] : null);
    if (!button) { return 'no-button'; }
    if (button.disabled) { return 'button-disabled'; }
    button.click();
    return 'submitted';
    """

    private static let clearScript = """
    const password = document.querySelector('input[type=password]');
    if (!password) { return 'no-password-field'; }
    const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
    setter.call(password, '');
    password.dispatchEvent(new Event('input', { bubbles: true }));
    password.dispatchEvent(new Event('change', { bubbles: true }));
    return 'cleared';
    """
}

extension LoginWebModel: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        loadError = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishLoading(with: nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishLoading(with: error)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        finishLoading(with: error)
    }
}

// 웹 page가 로그인 실패 같은 안내를 alert로 띄울 수 있다. 처리하지 않으면 WKWebView는 아무것도 보여 주지 않으므로,
// 사용자가 실패를 모르고 다시 시도하는 일이 없게 그대로 보여 준다.
// completion handler의 형식은 SDK 선언(@MainActor @Sendable)과 똑같이 적는다. 다르면 WebKit이 이 method를 부르지 않는다.
extension LoginWebModel: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // 새 창으로 열려는 link는 같은 화면에서 연다.
        if navigationAction.targetFrame == nil {
            webView.load(navigationAction.request)
        }
        return nil
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable () -> Void
    ) {
        show(Dialog(message: message, isConfirm: false, respond: { _ in completionHandler() }))
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        show(Dialog(message: message, isConfirm: true, respond: { accepted in completionHandler(accepted) }))
    }
}

private struct WebViewContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/// 로그인 화면.
/// 자동 로그인이 켜져 있으면 저장된 정보로 한 번 로그인하고 저절로 닫힌다.
/// 아니면 사용자가 직접 로그인하고, HT 홈 화면이 뜬 것을 본 뒤 "완료"를 누른다.
struct LoginView: View {
    private enum Phase {
        /// 사용자가 직접 로그인한다.
        case manual
        /// 자동 로그인: 로그인 입력란이 뜨기를 기다린다.
        case checking
        /// 자동 로그인: 입력하고 버튼을 눌렀다.
        case submitting
        /// 자동 로그인: 로그인됐고, 웹이 준비를 마치기를 기다린다.
        case finishing
        /// 자동 로그인이 확인되지 않았다. 자동 로그인은 멈춘 상태다.
        case failed
    }

    @EnvironmentObject private var session: SessionStore
    @StateObject private var web = LoginWebModel(startURL: HT.baseURL)
    @State private var phase = Phase.manual
    @State private var isFinishing = false
    @State private var autoNotice: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                banner
                WebViewContainer(webView: web.webView)
                    .allowsHitTesting(!isAutomatic)
            }
            .navigationTitle("HT 로그인")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        web.reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isAutomatic)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("완료") {
                        finish()
                    }
                    .disabled(isFinishing || phase == .submitting || phase == .finishing)
                }
            }
        }
        .task {
            web.start()
            await runAutoLogin()
        }
        .onDisappear {
            web.answer(false)
        }
        .alert("HT 웹 page", isPresented: dialogIsPresented, presenting: web.dialog) { dialog in
            Button("확인") {
                web.answer(true)
            }
            if dialog.isConfirm {
                Button("취소", role: .cancel) {
                    web.answer(false)
                }
            }
        } message: { dialog in
            Text(verbatim: dialog.message)
        }
    }

    private var isAutomatic: Bool {
        phase == .checking || phase == .submitting || phase == .finishing
    }

    private var banner: some View {
        VStack(alignment: .leading, spacing: 4) {
            if phase == .checking {
                Text("자동 로그인을 준비하는 중입니다. 이미 HT 홈 화면이 보이면 완료를 누르세요.")
            } else if isAutomatic {
                Text("자동 로그인 중입니다.")
            } else if phase == .failed {
                Text("자동 로그인이 확인되지 않아 멈췄습니다. 저장한 비밀번호가 틀렸을 수 있으니, 비밀번호를 직접 다시 입력해 로그인한 뒤 완료를 눌러 주세요. 자동 로그인은 설정에서 다시 켤 수 있습니다.")
                    .foregroundStyle(.orange)
            } else {
                Text("로그인한 뒤 HT 홈 화면이 보이면 완료를 누르세요.")
                if let notice = autoNotice ?? session.loginNotice {
                    Text(verbatim: notice)
                        .foregroundStyle(.orange)
                }
                if session.hasCredential && session.autoLoginSuspended {
                    Text("자동 로그인은 멈춰 있습니다. 설정에서 다시 켤 수 있습니다.")
                        .foregroundStyle(.secondary)
                }
            }
            if let error = web.loadError {
                Text(verbatim: error)
                    .foregroundStyle(.red)
            }
            if web.isLoading || isAutomatic {
                ProgressView()
                    .progressViewStyle(.linear)
            }
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(uiColor: .secondarySystemBackground))
    }

    /// 창의 답은 버튼이 정한다. 닫힐 때 SwiftUI가 부르는 setter에서는 답하지 않는다.
    /// (setter가 버튼보다 먼저 불리면 "확인"이 "취소"로 바뀔 수 있다)
    private var dialogIsPresented: Binding<Bool> {
        Binding(
            get: { web.dialog != nil },
            set: { _ in }
        )
    }

    /// 사용자가 "완료"를 눌렀을 때.
    private func finish() {
        isFinishing = true
        Task {
            await complete(automatic: false)
            isFinishing = false
        }
    }

    private func complete(automatic: Bool) async {
        let userAgent = await web.userAgent()
        await session.completeLogin(userAgent: userAgent, automatic: automatic)
    }

    /// 자동 로그인. 로그인 버튼은 많아야 한 번 누르고, 다시 시도하지 않는다.
    private func runAutoLogin() async {
        guard let credential = session.credentialForAutoLogin() else {
            return
        }

        phase = .checking
        guard await web.waitForLoginForm(timeout: 8) else {
            // 로그인 입력란이 없다. 이미 로그인된 화면일 수 있으니 사용자가 보고 "완료"를 누른다.
            phase = .manual
            return
        }

        // 누르기 직전에 한 번 더 확인하고 곧바로 자동 로그인을 멈춰 둔다. 이 뒤로는 다시 누를 수 없다.
        guard !Task.isCancelled, !isFinishing, session.autoLoginWillSubmit() else {
            phase = .manual
            return
        }
        phase = .submitting
        let outcome = await web.fillAndSubmit(credential)
        if case .skipped(let reason) = outcome {
            session.autoLoginDidNotSubmit()
            autoNotice = "자동 입력을 하지 못했습니다 (\(reason)). 직접 로그인해 주세요."
            phase = .manual
            return
        }

        guard await web.waitUntilLeavesLogin(timeout: 10) else {
            // 로그인됐는지 확인되지 않았다. 자동 로그인은 멈춘 채로 두고 사용자에게 맡긴다.
            // 화면을 사용자에게 돌려주기 전에, 같은 값이 그대로 다시 나가지 않게 비밀번호 칸을 비운다.
            await web.clearPasswordField()
            phase = .failed
            return
        }

        // 여기서는 자동 로그인을 다시 켜지 않는다. 이어지는 첫 API 요청이 성공해야 켜진다. (SessionStore)
        phase = .finishing
        await web.waitForPageToSettle()
        await complete(automatic: true)
        phase = .manual
    }
}
