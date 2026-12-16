import Foundation
import Security

/// 자동 로그인에 쓰는 ID와 비밀번호.
struct LoginCredential: Codable {
    let id: String
    let password: String
}

/// ID와 비밀번호를 iPhone Keychain에만 보관한다. (2026-12-16 사용자 결정)
/// 값은 기록하지 않고, 화면에 다시 보여 주지 않으며, 로그인 요청을 만들 때(직접 로그인)나 HT 로그인 화면에 입력할 때만 읽는다.
enum CredentialStore {
    private static let service = "local.homecontrol.autologin"
    private static let account = "ht"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    /// 저장에 성공하면 true. 서명 방식에 따라 Keychain을 못 쓰는 경우에는 false가 된다.
    static func save(_ credential: LoginCredential) -> Bool {
        guard let data = try? JSONEncoder().encode(credential) else {
            return false
        }
        _ = SecItemDelete(baseQuery as CFDictionary)
        var query = baseQuery
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    static func load() -> LoginCredential? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(LoginCredential.self, from: data)
    }

    static func delete() {
        _ = SecItemDelete(baseQuery as CFDictionary)
    }
}
