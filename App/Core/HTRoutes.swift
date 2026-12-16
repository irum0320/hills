import Foundation

// 주소, command 이름, 값의 표. 줄마다 문서의 근거를 적는다.
//   확인됨    = 실제 요청과 응답으로 확인한 것
//   코드 기준 = 웹의 공개 JS에서 읽은 것. 실제 요청으로는 확인하지 않음
// 기기 ID는 여기에 적지 않는다. 목록 API에서 읽는다.

enum HT {
    static let origin = "https://www2.hthomeservice.com"
    static let baseURL = URL(string: origin)!
    static let cookieDomain = "hthomeservice.com"

    /// 로그인 화면의 경로. 로그인 안 된 상태에서 base URL을 열면 여기로 온다. (관찰됨, 2026-12-16)
    static let loginPath = "/login"

    /// 저장된 User-Agent가 없을 때 쓰는 값. iPhone의 WKWebView가 보내는 것과 같은 모양이다.
    /// 서버가 User-Agent를 검사하는지는 모른다. (추측에 대한 대비)
    static let fallbackUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"

    /// 설정 온도 범위. 난방과 에어컨 모두 5~40, 1 단위. (확인됨, 문서 4.6절)
    static let temperatureRange = 5...40
}

/// `statusList`와 제어 body에 쓰는 command 이름. 상태 응답의 이름을 따른다. (문서 4.6절)
enum HTCommand {
    static let power = "power"
    static let wind = "wind"
    static let mode = "mode"
    static let setTemperature = "setTemperature"
    static let currTemperature = "currTemperature"
    /// 대기전력 콘센트의 절전. 속성 API의 이름은 `sleepMode`지만 상태 응답은 `sleep`이다. (확인됨, 문서 4.6절)
    static let sleep = "sleep"
    /// 대기전력 콘센트의 현재 사용량. (확인됨, 문서 4.5절)
    static let currentWatt = "currentWatt"
    /// 가스 감지와 화재 감지. 값은 `detected` 또는 `undetected`. (확인됨, 문서 4.5절)
    static let gas = "gas"
    static let fire = "fire"
    /// 일괄 스위치의 소등 상태. `on`이면 소등, `off`면 점등. (상태는 확인됨, 문서 4.5절)
    static let light = "light"
}

enum HTDetection {
    static let detected = "detected"
}

enum HTPower {
    static let on = "on"
    static let off = "off"
}

/// 앱이 다루는 기기 종류.
enum DeviceKind: String, CaseIterable {
    case light
    case heating
    case aircon
    case fan
    /// 대기전력 콘센트.
    case wallsocket
    /// 가스 밸브. 잠그기만 할 수 있다. (문서 4.7절)
    case gas
    /// 일괄 스위치. 웹에는 이 단지에서 화면이 막혀 있다. (문서 4.10절)
    case multiSwitch = "multi_switch"

    /// 목록 API의 `deviceType` 값. (확인됨, 문서 4.5절)
    var deviceType: String {
        rawValue
    }

    /// 상태 조회에 쓰는 URL 이름. (확인됨, 문서 4.5절)
    var urlName: String {
        switch self {
        case .light: return "lights"
        case .heating: return "heaters"
        case .aircon: return "aircons"
        case .fan: return "fans"
        case .wallsocket: return "wall-sockets"
        case .gas: return "gases"
        case .multiSwitch: return "switches"
        }
    }

    /// 제어 요청을 보낼 URL 이름. 웹이 실제로 보내서 확인된 경로를 그대로 쓴다. (문서 4.9절)
    func controlURLName(command: String, value: String) -> String {
        switch self {
        case .light:
            return "lights"
        case .heating:
            return "heaters"
        case .aircon:
            // 에어컨 온도는 웹이 heaters로 보낸다.
            return command == HTCommand.setTemperature ? "heaters" : "aircons"
        case .fan:
            // 환기는 켜기만 fans로, 끄기와 풍량은 웹이 aircons로 보낸다.
            return command == HTCommand.power && value == HTPower.on ? "fans" : "aircons"
        case .wallsocket:
            // 전원 켜기/끄기는 이 주소로 된다. (확인됨, 2026-12-16 기기에서)
            return "wall-sockets"
        case .gas:
            // 코드 기준. 실제로 보내 본 적이 없다. (문서 4.5절)
            return "gases"
        case .multiSwitch:
            // 주소는 웹 코드와 같다. 보내는 command(`light`)는 문서 4.10절의 후보다. 보내 본 적이 없다.
            return "switches"
        }
    }

    /// 실제 조작으로 확인된 제어인지. false면 코드 기준이다. (문서 4.5절, 4.9절)
    func isConfirmed(_ command: String) -> Bool {
        switch self {
        case .light, .fan:
            return true
        case .heating:
            return command == HTCommand.setTemperature   // power는 코드 기준
        case .aircon:
            return command != HTCommand.mode             // mode는 코드 기준
        case .wallsocket:
            return true                                  // power와 sleep 모두 기기에서 확인됨 (2026-12-16)
        case .gas:
            return false                                 // power=off는 코드 기준
        case .multiSwitch:
            return false                                 // light는 후보 (문서 4.10절)
        }
    }

    var title: String {
        switch self {
        case .light: return "조명"
        case .heating: return "난방"
        case .aircon: return "에어컨"
        case .fan: return "환기"
        case .wallsocket: return "콘센트"
        case .gas: return "가스"
        case .multiSwitch: return "일괄 스위치"
        }
    }

    var symbol: String {
        switch self {
        case .light: return "lightbulb"
        case .heating: return "flame"
        case .aircon: return "snowflake"
        case .fan: return "wind"
        case .wallsocket: return "powerplug"
        case .gas: return "flame"
        case .multiSwitch: return "lightbulb.slash"
        }
    }
}

/// 풍량 값. 에어컨과 환기 공통. (확인됨, 문서 4.6절)
/// 꺼져 있는 환기는 `stop`으로 읽히지만 보내는 값으로는 쓰지 않는다.
enum Wind: String, CaseIterable, Identifiable {
    case light
    case mid
    case pow

    var id: String {
        rawValue
    }

    var label: String {
        switch self {
        case .light: return "약"
        case .mid: return "중"
        case .pow: return "강"
        }
    }
}

/// 에어컨 mode 값. 상태에서 본 것은 `cool`뿐이고 나머지는 웹 코드에 있는 값이다. (코드 기준, 문서 4.6절)
/// 웹 화면에는 냉방 버튼이 없어서, 되돌릴 수 있게 `cool`을 넣어 둔다. (문서 4.9절)
enum AirconMode: String, CaseIterable, Identifiable {
    case auto
    case cool
    case dehumidify
    case airwash

    var id: String {
        rawValue
    }

    /// `airwash`의 표시 이름은 웹 버튼 "송풍"에 맞춘 추측이다.
    var label: String {
        switch self {
        case .auto: return "자동"
        case .cool: return "냉방"
        case .dehumidify: return "제습"
        case .airwash: return "송풍"
        }
    }

    /// 서버가 준 값을 한글 이름과 함께 보여 준다. 모르는 값은 그대로 보여 준다.
    static func title(for raw: String?) -> String {
        guard let raw = raw, !raw.isEmpty else { return "정보 없음" }
        guard let mode = AirconMode(rawValue: raw) else { return raw }
        return "\(mode.label) (\(raw))"
    }
}
