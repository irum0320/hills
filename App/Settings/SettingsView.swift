import SwiftUI

/// 설정. 이 화면이 보내는 요청은 마이 힐스 "로그인" 버튼의 1회뿐이다.
struct SettingsView: View {
    let model: AppModel

    @EnvironmentObject private var session: SessionStore
    @State private var isConfirmingLogout = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("마지막 로그인", value: lastLoginText)
                    Button("다시 로그인") {
                        session.requestLogin()
                    }
                    Button("로그아웃", role: .destructive) {
                        isConfirmingLogout = true
                    }
                } header: {
                    Text("로그인")
                } footer: {
                    Text("로그아웃은 이 기기에 있는 cookie와 웹 데이터만 지우고, 자동 로그인을 멈춥니다. 서버에는 요청을 보내지 않습니다.")
                }

                AutoLoginSection()

                MyHillsSection()

                Section {
                    NavigationLink("요청 기록") {
                        DiagnosticsView()
                    }
                } header: {
                    Text("진단")
                } footer: {
                    Text("기기 ID는 가려서 기록합니다. 앱을 끄면 사라집니다.")
                }

                Section {
                    LabeledContent("버전", value: versionText)
                } header: {
                    Text("정보")
                }
            }
            .navigationTitle("설정")
            .confirmationDialog("로그아웃할까요?", isPresented: $isConfirmingLogout, titleVisibility: .visible) {
                Button("로그아웃", role: .destructive) {
                    Task {
                        await model.logout()
                    }
                }
                Button("취소", role: .cancel) {}
            }
        }
    }

    private var lastLoginText: String {
        guard let date = session.lastLogin else { return "없음" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}

/// 자동 로그인 설정. ID와 비밀번호는 Keychain에만 저장하고, 저장한 뒤에는 화면에 다시 보여 주지 않는다.
private struct AutoLoginSection: View {
    @EnvironmentObject private var session: SessionStore

    @State private var userID = ""
    @State private var password = ""
    @State private var showsPassword = false
    @State private var saveFailed = false

    var body: some View {
        Section {
            if session.hasCredential {
                LabeledContent("상태", value: statusText)
                if session.autoLoginSuspended && !session.autoLoginAwaitingProof {
                    Button("다시 켜기") {
                        session.resumeAutoLogin()
                    }
                }
                Button("저장한 로그인 정보 삭제", role: .destructive) {
                    session.deleteCredential()
                }
            } else {
                // textContentType은 주지 않는다. iOS가 이 값을 암호 앱(iCloud Keychain)에 따로 저장하자고 권하지 않게 한다.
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
                Button("Keychain에 저장") {
                    save()
                }
                .disabled(trimmedID.isEmpty || password.isEmpty)
                if saveFailed {
                    Text("Keychain에 저장하지 못했습니다.")
                        .foregroundStyle(.red)
                }
            }
        } header: {
            Text("자동 로그인")
        } footer: {
            Text("ID와 비밀번호는 이 iPhone의 Keychain에만 보관합니다. session이 만료되면 HT 로그인 화면에 대신 입력하고 로그인 버튼을 한 번만 누릅니다. 로그인된 것이 확인되지 않으면 계정 잠금을 피하려고 자동 로그인을 멈춥니다. 저장할 때 틀리지 않게 확인해 주세요. 앱을 지워도 Keychain의 값은 남을 수 있으니, 앱을 지우기 전에 저장한 로그인 정보를 삭제해 주세요.")
        }
    }

    private var statusText: String {
        if !session.autoLoginSuspended {
            return "사용 중"
        }
        // 자동 로그인 직후. 다음 요청이 성공하면 "사용 중"으로 돌아간다.
        return session.autoLoginAwaitingProof ? "확인 중" : "멈춤"
    }

    private var trimmedID: String {
        userID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save() {
        if session.saveCredential(id: trimmedID, password: password) {
            userID = ""
            password = ""
            showsPassword = false
            saveFailed = false
        } else {
            saveFailed = true
        }
    }
}

/// 마이 힐스 로그인. 엘리베이터 호출에만 쓴다. HT 로그인과는 다른 계정이다.
/// ID와 비밀번호는 로그인 요청에만 쓰고 저장하지 않는다. Keychain에는 token만 둔다.
private struct MyHillsSection: View {
    @EnvironmentObject private var hills: HillsStore

    @State private var userID = ""
    @State private var password = ""
    @State private var showsPassword = false

    var body: some View {
        Section {
            if hills.isSignedIn {
                LabeledContent("상태", value: "로그인됨")
                if let date = hills.signedInAt {
                    LabeledContent("로그인한 때", value: date.formatted(date: .abbreviated, time: .shortened))
                }
                Button("마이 힐스 로그아웃", role: .destructive) {
                    hills.signOut()
                }
            } else {
                // textContentType은 주지 않는다. iOS가 이 값을 암호 앱에 저장하자고 권하지 않게 한다.
                TextField("마이 힐스 아이디", text: $userID)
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
                Button {
                    signIn()
                } label: {
                    HStack {
                        Text("로그인")
                        Spacer()
                        if hills.isSigningIn {
                            ProgressView()
                        }
                    }
                }
                .disabled(trimmedID.isEmpty || password.isEmpty || hills.isSigningIn)
            }
            if let error = hills.signInError {
                Text(verbatim: error)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("마이 힐스 (엘리베이터 호출)")
        } footer: {
            Text("ID와 비밀번호는 로그인 요청에만 쓰고 저장하지 않습니다. 받은 token만 이 iPhone의 Keychain에 둡니다. 로그인은 버튼을 누를 때 한 번만 보내고, 틀려도 다시 시도하지 않습니다. 로그아웃은 이 기기의 token만 지우고 서버에는 요청을 보내지 않습니다.")
        }
    }

    private var trimmedID: String {
        userID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func signIn() {
        let id = trimmedID
        let secret = password
        // 틀린 비밀번호를 같은 값으로 다시 누르지 않게, 결과와 상관없이 입력란에서 지운다.
        password = ""
        showsPassword = false
        Task {
            if await hills.signIn(id: id, password: secret) {
                userID = ""
            }
        }
    }
}

/// 최근 요청 기록. 문제가 생겼을 때 서버가 무엇을 돌려줬는지 확인하는 용도다.
struct DiagnosticsView: View {
    @EnvironmentObject private var log: RequestLog

    var body: some View {
        List {
            if log.entries.isEmpty {
                Text("아직 보낸 요청이 없습니다.")
                    .foregroundStyle(.secondary)
            }
            ForEach(log.entries) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "\(entry.method) \(entry.path)")
                        .font(.system(.footnote, design: .monospaced))
                    Text(verbatim: entry.time.formatted(date: .omitted, time: .standard) + " · " + entry.result)
                        .font(.caption)
                    if !entry.detail.isEmpty {
                        Text(verbatim: entry.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .textSelection(.enabled)
            }
        }
        .navigationTitle("요청 기록")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("지우기") {
                    log.clear()
                }
                .disabled(log.entries.isEmpty)
            }
        }
    }
}
