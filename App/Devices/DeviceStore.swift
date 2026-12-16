import Foundation

/// 한 종류의 기기 목록과 상태를 들고, 사용자가 누른 제어를 보낸다.
/// 요청은 화면을 열 때와 버튼을 누를 때만 나간다. timer와 자동 재시도는 없다. (문서 6장)
@MainActor
final class DeviceStore: ObservableObject {
    let kind: DeviceKind

    @Published private(set) var devices: [Device] = []
    @Published private(set) var isLoading = false
    @Published private(set) var lastLoaded: Date?
    @Published private(set) var loadError: String?
    /// 방 단위 켜기/끄기가 진행 중인 방 이름.
    @Published private(set) var batchGroup: String?
    /// 알림 창으로 보여 줄 문장.
    @Published var notice: String?
    /// 보내고 결과를 기다리는 명령. 기기마다 하나만 둔다.
    @Published private var pending: [String: StatusItem] = [:]

    private let client: HTClient
    private var loadTask: Task<Void, Never>?

    /// 탭을 열거나 앱으로 돌아올 때마다 새로 읽는다. 다만 이 시간 안에 읽은 목록이 있으면 요청하지 않는다.
    /// 탭을 빠르게 오갈 때 요청이 겹치지 않게 하는 정도로만 짧게 둔다. (2026-12-16, 전에는 60초)
    private static let freshness: TimeInterval = 5

    init(kind: DeviceKind, client: HTClient) {
        self.kind = kind
        self.client = client
    }

    // MARK: - 읽기

    /// 탭을 열거나 앱으로 돌아왔을 때.
    func loadIfStale() async {
        if let last = lastLoaded, Date().timeIntervalSince(last) < Self.freshness {
            return
        }
        await reload()
    }

    /// 목록과 상태를 요청 한 번으로 읽는다. 이미 읽는 중이면 그 요청을 같이 기다린다.
    func reload() async {
        if let running = loadTask {
            await running.value
            return
        }
        // 화면이 바뀌어도 보낸 요청은 끝까지 받도록 따로 띄운다.
        let task = Task { await self.fetch() }
        loadTask = task
        await task.value
        loadTask = nil
    }

    private func fetch() async {
        isLoading = true
        defer { isLoading = false }
        do {
            devices = try await client.devices(of: kind)
            lastLoaded = Date()
            loadError = nil
        } catch let error as HTError {
            loadError = error.userMessage
        } catch {
            loadError = "알 수 없는 오류가 났습니다."
        }
    }

    /// 로그아웃할 때 화면에 남은 내용을 지운다.
    func reset() {
        devices = []
        lastLoaded = nil
        loadError = nil
        notice = nil
        pending = [:]
    }

    // MARK: - 화면에 보여 줄 값

    func isBusy(_ device: Device) -> Bool {
        pending[device.id] != nil
    }

    /// 결과를 기다리는 명령이 있으면 그 값을, 없으면 서버가 준 값을 돌려준다.
    func value(_ command: String, of device: Device) -> String? {
        if let waiting = pending[device.id], waiting.command == command {
            return waiting.value
        }
        return device.value(of: command)
    }

    /// 온도처럼 숫자인 값. "19"와 "19.0"을 모두 읽는다.
    func number(_ command: String, of device: Device) -> Int? {
        guard let text = value(command, of: device), let number = Double(text) else {
            return nil
        }
        // "nan"이나 지나치게 큰 값이면 nil. (`Int(_:)`는 그런 값에서 앱을 멈춘다)
        return Int(exactly: number.rounded())
    }

    // MARK: - 제어

    /// 버튼에서 부른다.
    func submit(_ command: String, _ value: String, to device: Device) {
        Task { await self.send(command, value, to: device) }
    }

    /// 명령 하나를 PUT 1회로 보낸다. 상태가 보낸 값으로 확인되면 true.
    ///
    /// PUT 응답에 새 값이 없으면 그 기기만 한 번 다시 조회한다. (문서 6장)
    /// 그래도 값이 다르면 다시 보내지 않고 사용자에게 알린다.
    @discardableResult
    func send(_ command: String, _ value: String, to device: Device) async -> Bool {
        let id = device.id
        guard pending[id] == nil else { return false }
        // 가스는 잠그기만, 그것도 열려 있다고 읽힐 때만 보낸다. 화면이 잘못 불러도 여기서 막는다. (문서 6장)
        if kind == .gas {
            guard command == HTCommand.power, value == HTPower.off,
                  currentValue(command, of: id) == HTPower.on else {
                return false
            }
        }
        // 일괄 스위치는 소등(`light`)만 다룬다. 같은 기기의 가스 항목은 보내지 않는다.
        if kind == .multiSwitch {
            guard command == HTCommand.light, value == HTPower.on || value == HTPower.off else {
                return false
            }
        }
        pending[id] = StatusItem(command: command, value: value)
        defer { pending[id] = nil }

        do {
            let returned = try await client.control(kind: kind, deviceID: id, command: command, value: value)
            merge(returned, into: id)
            if Self.matches(currentValue(command, of: id), value) {
                return true
            }

            let fetched = try await client.status(kind: kind, deviceID: id)
            merge(fetched, into: id)
            if Self.matches(currentValue(command, of: id), value) {
                return true
            }

            let now = currentValue(command, of: id) ?? "없음"
            notice = "요청은 전달됐지만 상태가 바뀌지 않았습니다.\n보낸 값: \(command)=\(value)\n현재 값: \(now)\n잠시 뒤 당겨서 새로고침해 확인해 주세요."
            return false
        } catch let error as HTError {
            if let message = error.userMessage {
                notice = message
            }
            return false
        } catch {
            notice = "알 수 없는 오류가 났습니다."
            return false
        }
    }

    /// 방 단위 켜기/끄기. 버튼에서 부른다.
    func submitPower(_ isOn: Bool, group: String, devices targets: [Device]) {
        Task { await self.setPower(isOn, group: group, devices: targets) }
    }

    /// 일괄 제어 endpoint가 없어서 기기마다 PUT을 보낸다. (문서 4.7절)
    /// 이미 원하는 상태인 기기는 건너뛰고, 앞 요청이 끝난 뒤 다음 요청을 보낸다. 실패하면 멈춘다.
    private func setPower(_ isOn: Bool, group: String, devices targets: [Device]) async {
        guard batchGroup == nil else { return }
        batchGroup = group
        defer { batchGroup = nil }

        let wanted = isOn ? HTPower.on : HTPower.off
        for target in targets {
            guard let device = devices.first(where: { $0.id == target.id }), device.isUsable else {
                continue
            }
            if device.value(of: HTCommand.power) == wanted {
                continue
            }
            let succeeded = await send(HTCommand.power, wanted, to: device)
            if !succeeded {
                break
            }
        }
    }

    // MARK: - 상태 반영

    private func currentValue(_ command: String, of id: String) -> String? {
        devices.first(where: { $0.id == id })?.value(of: command)
    }

    /// 응답에 온 항목만 바꾼다. 응답이 일부 command만 담고 있어도 나머지는 그대로 둔다.
    private func merge(_ items: [StatusItem], into id: String) {
        guard !items.isEmpty, let index = devices.firstIndex(where: { $0.id == id }) else {
            return
        }
        var list = devices[index].statusList
        for item in items where !item.command.isEmpty {
            if let position = list.firstIndex(where: { $0.command == item.command }) {
                list[position] = item
            } else {
                list.append(item)
            }
        }
        devices[index].statusList = list
    }

    private static func matches(_ current: String?, _ wanted: String) -> Bool {
        guard let current = current else { return false }
        if let lhs = Double(current), let rhs = Double(wanted) {
            return lhs == rhs
        }
        return current == wanted
    }
}
