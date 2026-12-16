import Foundation

// 응답 JSON의 모양. 문서 1장, 4.2절, 4.3절에서 확인된 것을 따른다.
// 숫자도 문자열로 오고 빈 값이 null일 수 있어서, 형식이 조금 달라도 읽히게 느슨하게 decoding한다.

/// 문자열, 숫자, bool 가운데 어느 것으로 와도 문자열로 읽는다. null이나 그 밖의 형식은 nil이다.
struct LooseString: Decodable {
    let value: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = nil
        } else if let text = try? container.decode(String.self) {
            value = text
        } else if let flag = try? container.decode(Bool.self) {
            value = flag ? "true" : "false"
        } else if let number = try? container.decode(Int.self) {
            value = String(number)
        } else if let number = try? container.decode(Double.self) {
            value = String(number)
        } else {
            value = nil
        }
    }
}

extension KeyedDecodingContainer {
    /// key가 없거나 null이거나 형식이 달라도 빈 문자열로 읽는다. 앞뒤 공백은 뗀다.
    func looseText(_ key: Key) -> String {
        let raw = (try? decode(LooseString.self, forKey: key))?.value ?? ""
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// `statusList`의 한 줄. 제어 body의 `commandList`도 같은 모양이다.
struct StatusItem: Decodable, Equatable {
    let command: String
    let value: String

    init(command: String, value: String) {
        self.command = command
        self.value = value
    }

    private enum CodingKeys: String, CodingKey {
        case command, value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // `errorCode `처럼 이름 끝에 공백이 붙어 오는 command가 있어서 공백을 뗀다. (문서 4.5절)
        command = container.looseText(.command)
        value = container.looseText(.value)
    }
}

/// 목록 API의 기기 하나. (확인됨, 문서 4.2절)
struct Device: Decodable, Identifiable, Equatable {
    let id: String
    let deviceType: String
    let deviceName: String
    let deviceLocation: String
    let deviceDetailName: String
    let state: String
    var statusList: [StatusItem]

    private enum CodingKeys: String, CodingKey {
        case id, deviceType, deviceName, deviceLocation, deviceDetailName, state, statusList
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.looseText(.id)
        deviceType = container.looseText(.deviceType)
        deviceName = container.looseText(.deviceName)
        deviceLocation = container.looseText(.deviceLocation)
        deviceDetailName = container.looseText(.deviceDetailName)
        state = container.looseText(.state)
        // `statusList`가 null인 기기도 있다. (문서 4.10절)
        statusList = (try? container.decode([StatusItem].self, forKey: .statusList)) ?? []
    }
}

extension Device {
    /// 방 안에서 쓰는 짧은 이름. 예: "조명1"
    var shortName: String {
        deviceDetailName.isEmpty ? deviceName : deviceDetailName
    }

    /// 방 이름을 붙인 이름. 예: "거실 조명1" (문서 4.2절)
    var fullName: String {
        [deviceLocation, shortName].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// `state`는 NORMAL과 INIT을 봤고, 웹 코드에는 ERROR(사용 불가)가 있다.
    var isUsable: Bool {
        state != "ERROR"
    }

    func value(of command: String) -> String? {
        statusList.first { $0.command == command }?.value
    }
}

/// 모든 응답에 공통인 결과 부분. (문서 1장)
struct ResponseHeader: Decodable {
    let resultStatus: String
    let resultCode: String
    let errorCode: String
    let resultMessage: String

    private enum CodingKeys: String, CodingKey {
        case resultStatus, resultCode, errorCode, resultMessage
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        resultStatus = container.looseText(.resultStatus)
        resultCode = container.looseText(.resultCode)
        errorCode = container.looseText(.errorCode)
        resultMessage = container.looseText(.resultMessage)
    }

    /// 오류 숫자는 `resultCode` 또는 `errorCode`로 온다. (코드 기준)
    var code: String {
        resultCode.isEmpty ? errorCode : resultCode
    }

    var isFailure: Bool {
        resultStatus.lowercased() == "fail"
    }
}

/// `{ "data": ... }` 부분만 읽는다.
struct DataEnvelope<Payload: Decodable>: Decodable {
    let data: Payload?
}

struct DeviceListPayload: Decodable {
    let deviceList: [Device]
}

/// 기기 1개의 상태 응답. PUT 응답도 같은 모양으로 보인다. (코드 기준, 문서 4.4절)
struct DeviceStatusPayload: Decodable {
    let statusList: [StatusItem]

    private enum CodingKeys: String, CodingKey {
        case statusList
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        statusList = (try? container.decode([StatusItem].self, forKey: .statusList)) ?? []
    }
}

/// `/loginWithRefreshToken` 응답에서 웹이 확인하는 값. (코드 기준, 문서 2장)
struct RefreshPayload: Decodable {
    let loggedOut: Bool

    private enum CodingKeys: String, CodingKey {
        case logout
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        loggedOut = container.looseText(.logout).lowercased() == "true"
    }
}

/// 제어 body. 값은 숫자도 문자열로 보낸다. (코드 기준, 문서 4.4절)
struct ControlBody: Encodable {
    struct Item: Encodable {
        let command: String
        let value: String
    }

    let commandList: [Item]
}
