import CommonCrypto
import CryptoKit
import Foundation

/// HT 로그인 page가 ID와 비밀번호에 거는 암호화. (코드 기준, 2026-12-16에 공개 JS에서 읽음)
///
/// 웹은 `CryptoJS.AES.encrypt(글자, passphrase).toString()`을 쓴다. 그 결과는 OpenSSL과 같은 형식이다.
/// - 무작위 salt 8 byte
/// - key 32 byte와 IV 16 byte: MD5를 1회씩 이어 붙이는 방식(EVP_BytesToKey)
/// - AES-256-CBC, PKCS7 padding
/// - base64("Salted__" + salt + 암호문)
///
/// 암호화가 조금이라도 다르면 서버는 "비밀번호 틀림"으로 세고, 5회면 계정이 잠긴다.
/// 그래서 보내기 전에 `selfTest()`로 미리 계산해 둔 답과 맞는지 확인한다.
enum HTCrypto {
    /// 웹의 공개 bundle에 상수로 들어 있는 passphrase. 계정과 무관한 값이고 secret이 아니다.
    static let passphrase = "hTsEcret"

    static func encrypt(_ text: String) -> String? {
        // `UInt8.random`은 system의 안전한 난수 생성기를 쓴다.
        let salt = Data((0..<8).map { _ in UInt8.random(in: UInt8.min...UInt8.max) })
        return encrypt(text, passphrase: passphrase, salt: salt)
    }

    /// OpenSSL 4.1의 `enc -aes-256-cbc -md md5`로 만든 답과 비교한다. 시험용 문구라 실제 값과 무관하다.
    static func selfTest() -> Bool {
        let salt = Data([1, 2, 3, 4, 5, 6, 7, 8])
        let expected = "U2FsdGVkX18BAgMEBQYHCIcEw0+JBrF7K7xzta0p7CcC90ANVj+4+zw7u6grmaez"
        return encrypt("known-answer-test 123", passphrase: "kat-passphrase", salt: salt) == expected
    }

    static func encrypt(_ text: String, passphrase: String, salt: Data) -> String? {
        let plain = Data(text.utf8)
        guard salt.count == 8, !plain.isEmpty else { return nil }

        // EVP_BytesToKey: D1 = MD5(passphrase + salt), D2 = MD5(D1 + passphrase + salt), ...
        let secret = Data(passphrase.utf8)
        var derived = Data()
        var block = Data()
        while derived.count < kCCKeySizeAES256 + kCCBlockSizeAES128 {
            var material = block
            material.append(secret)
            material.append(salt)
            block = Data(Insecure.MD5.hash(data: material))
            derived.append(block)
        }
        let key = [UInt8](derived.prefix(kCCKeySizeAES256))
        let iv = [UInt8](derived.dropFirst(kCCKeySizeAES256).prefix(kCCBlockSizeAES128))
        let input = [UInt8](plain)

        var output = [UInt8](repeating: 0, count: input.count + kCCBlockSizeAES128)
        var moved = 0
        let result = CCCrypt(
            CCOperation(kCCEncrypt),
            CCAlgorithm(kCCAlgorithmAES),
            CCOptions(kCCOptionPKCS7Padding),
            key, key.count,
            iv,
            input, input.count,
            &output, output.count,
            &moved
        )
        guard result == CCCryptorStatus(kCCSuccess), moved > 0 else { return nil }

        var message = Data("Salted__".utf8)
        message.append(salt)
        message.append(contentsOf: output[0..<moved])
        return message.base64EncodedString()
    }
}
