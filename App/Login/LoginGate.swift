import SwiftUI

/// 로그인이 필요할 때 보이는 화면. HT 웹 화면을 띄우지 않고 직접 로그인한다. (2026-12-16 사용자 결정)
///
/// - 저장된 로그인 정보가 있고 자동 로그인이 켜져 있으면 로그인 요청을 1회 보낸다. 화면에는 진행 표시만 보인다.
/// - 그렇지 않거나 실패하면 ID와 비밀번호를 넣는 화면을 보여 준다. "로그인"을 누를 때마다 요청 1회다.
/// - 스스로 다시 시도하지 않는다. 5회 틀리면 계정이 잠기기 때문이다. (문서 2장)
/// - 직접 로그인이 안 될 때를 대비해 HT 웹 화면(`LoginView`)으로 가는 버튼을 둔다.
struct LoginGate: View {
    let client: HTClient

    @EnvironmentObject private var session: SessionStore

    private enum Phase {
        case deciding
        case signingIn
        case form
        case web
    }

    @State private var phase = Phase.deciding
    @State private var userID = ""
    @State private var password = ""
    @State private var showsPassword = false
    @State private var savesCredential = true
    @State private var isWorking = false
    @State private var message: String?

    var body: some View {
        Group {
            switch phase {
            case .deciding, .signingIn:
                ProgressView("로그인하는 중")
            case .form:
                form
            case .web:
                LoginView()
            }
        }
        .onAppear {
            start()
        }
    }

    // MARK: - 자동 로그인

    /// 화면이 뜰 때 한 번. 허용 여부 확인과 멈춤 표시는 `autoLoginWillSubmit`이 한 번에 한다.
    private func start() {
        guard phase == .deciding else { return }
        guard let credential = session.credentialForAutoLogin(), session.autoLoginWillSubmit() else {
            phase = .form
            return
        }
        phase = .signingIn
        // 화면이 바뀌어도 보낸 요청은 끝까지 받도록 따로 띄운다.
        Task {
            await attempt(credential, automatic: true, save: false)
        }
    }

    // MARK: - 직접 입력

    private var form: some View {
        NavigationStack {
            Form {
                if let notice = session.loginNotice {
                    Section {
                        Label(notice, systemImage: "info.circle")
                    }
                }

                Section {
                    // textContentType은 주지 않는다. iOS가 이 값을 암호 앱에 저장하자고 권하지 않게 한다.
                    TextField("아이디", text: $userID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if showsPassword {
                        TextField("비밀번호", text: $password)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else {
                        SecureField("비밀번호", text: $password)
                    }
                    Toggle("비밀번호 표시", isOn: $showsPassword)
                    Toggle("Keychain에 저장해 자동 로그인", isOn: $savesCredential)
                } footer: {
                    Text("로그인 요청은 버튼을 누를 때 한 번만 보냅니다. 5회 틀리면 계정이 잠기니 틀렸다고 나오면 확인한 뒤에 다시 눌러 주세요.")
                }

                Section {
                    Button {
                        signIn()
                    } label: {
                        HStack {
                            Text("로그인")
                            Spacer()
                            if isWorking {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(trimmedID.isEmpty || password.isEmpty || isWorking)

                    if let message = message {
                        Text(verbatim: message)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button("HT 웹 화면으로 로그인") {
                        phase = .web
                    }
                    .disabled(isWorking)
                } footer: {
                    Text("직접 로그인이 되지 않을 때 씁니다.")
                }
            }
            .navigationTitle("HT 로그인")
        }
    }

    private var trimmedID: String {
        userID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func signIn() {
        guard !isWorking else { return }
        let credential = LoginCredential(id: trimmedID, password: password)
        let save = savesCredential
        // 틀린 비밀번호를 같은 값으로 다시 누르지 않게, 결과와 상관없이 입력란에서 지운다.
        password = ""
        showsPassword = false
        message = nil
        isWorking = true
        Task {
            await attempt(credential, automatic: false, save: save)
            isWorking = false
        }
    }

    // MARK: - 로그인 요청 1회

    private func attempt(_ credential: LoginCredential, automatic: Bool, save: Bool) async {
        do {
            try await client.directLogin(id: credential.id, password: credential.password)
            if save {
                // Keychain에 못 써도 로그인은 그대로 끝낸다.
                _ = session.saveCredential(id: credential.id, password: credential.password)
            }
            session.completeDirectLogin(automatic: automatic)
        } catch let error as DirectLoginError {
            if automatic, case .notSent = error {
                // 서버에 닿지 않았으므로 실패 횟수와 무관하다. 자동 로그인을 멈춰 둘 까닭이 없다.
                session.autoLoginDidNotSubmit()
            }
            message = automatic ? "자동 로그인이 되지 않았습니다. " + error.userMessage : error.userMessage
            phase = .form
        } catch {
            message = "로그인하지 못했습니다."
            phase = .form
        }
    }
}
