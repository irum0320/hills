import SwiftUI

// 기기 화면들이 같이 쓰는 부품.

/// 서버가 준 순서를 지키면서 방(`deviceLocation`)별로 묶은 기기들.
struct DeviceRoom: Identifiable {
    let name: String
    let devices: [Device]

    var id: String {
        name
    }

    /// `first`에 적은 이름으로 시작하는 방을 그 순서대로 앞에 둔다. 나머지는 서버가 준 순서 그대로다.
    static func group(_ devices: [Device], first: [String] = []) -> [DeviceRoom] {
        var order: [String] = []
        var grouped: [String: [Device]] = [:]
        for device in devices {
            let name = device.deviceLocation.isEmpty ? "기타" : device.deviceLocation
            if grouped[name] == nil {
                order.append(name)
            }
            grouped[name, default: []].append(device)
        }
        // 앞에 둘 이름마다 해당하는 방을 차례로 꺼내고, 남은 방을 뒤에 붙인다.
        var remaining = order
        var arranged: [String] = []
        for prefix in first {
            arranged.append(contentsOf: remaining.filter { $0.hasPrefix(prefix) })
            remaining.removeAll { $0.hasPrefix(prefix) }
        }
        arranged.append(contentsOf: remaining)
        return arranged.map { DeviceRoom(name: $0, devices: grouped[$0] ?? []) }
    }
}

/// 기기 탭의 공통 틀. 탭을 열 때 목록을 한 번 읽고, 당겨서 새로고침할 수 있다.
/// `also`와 `and`를 주면 다른 종류도 같은 화면에서 읽는다. 앞 요청이 끝난 뒤에 다음 요청을 보낸다.
struct DeviceScreen<Content: View>: View {
    @ObservedObject private var store: DeviceStore
    /// 두 번째, 세 번째 종류. 바뀌면 화면을 다시 그리려고 지켜본다. 없으면 `store`와 같은 객체를 넣어 둔다.
    @ObservedObject private var extra: DeviceStore
    @ObservedObject private var third: DeviceStore
    /// 실제로 받은 추가 종류만 순서대로 담는다. 읽기와 표시는 이 목록으로 한다.
    private let extras: [DeviceStore]
    private let title: String
    private let isActive: Bool
    private let content: Content

    @Environment(\.scenePhase) private var scenePhase

    init(
        store: DeviceStore,
        also extra: DeviceStore? = nil,
        and third: DeviceStore? = nil,
        title: String? = nil,
        isActive: Bool,
        @ViewBuilder content: () -> Content
    ) {
        _store = ObservedObject(wrappedValue: store)
        _extra = ObservedObject(wrappedValue: extra ?? store)
        _third = ObservedObject(wrappedValue: third ?? store)
        var others: [DeviceStore] = []
        if let extra = extra {
            others.append(extra)
        }
        if let third = third {
            others.append(third)
        }
        extras = others
        self.title = title ?? store.kind.title
        self.isActive = isActive
        self.content = content()
    }

    var body: some View {
        NavigationStack {
            List {
                if let error = store.loadError {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
                ForEach(extraErrors, id: \.self) { error in
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
                content
                if let date = store.lastLoaded {
                    Section {
                        EmptyView()
                    } footer: {
                        Text(verbatim: "마지막 갱신 " + date.formatted(date: .omitted, time: .shortened))
                    }
                }
            }
            .navigationTitle(title)
            .overlay {
                placeholder
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if isLoading {
                        ProgressView()
                    }
                }
            }
            .refreshable {
                await store.reload()
                for other in extras {
                    await other.reload()
                }
            }
        }
        // 이 탭이 보이게 되거나 앱으로 돌아왔을 때만 읽는다. 주기적으로 읽지 않는다.
        .task(id: shouldLoad) {
            if shouldLoad {
                await store.loadIfStale()
                // 앞 요청을 기다리는 사이에 탭을 떠났으면 다음 것은 보내지 않는다.
                for other in extras {
                    if Task.isCancelled {
                        break
                    }
                    await other.loadIfStale()
                }
            }
        }
        .alert("알림", isPresented: noticeIsPresented) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(verbatim: notice ?? "")
        }
    }

    private var isLoading: Bool {
        if store.isLoading {
            return true
        }
        for other in extras where other.isLoading {
            return true
        }
        return false
    }

    private var notice: String? {
        if let text = store.notice {
            return text
        }
        for other in extras {
            if let text = other.notice {
                return text
            }
        }
        return nil
    }

    private var isEmpty: Bool {
        if !store.devices.isEmpty {
            return false
        }
        for other in extras where !other.devices.isEmpty {
            return false
        }
        return true
    }

    /// 추가 종류의 읽기 오류. 어느 종류인지 앞에 붙인다.
    private var extraErrors: [String] {
        var list: [String] = []
        for other in extras {
            if let error = other.loadError {
                list.append(other.kind.title + ": " + error)
            }
        }
        return list
    }

    private var shouldLoad: Bool {
        isActive && scenePhase == .active
    }

    private var noticeIsPresented: Binding<Bool> {
        Binding(
            get: { notice != nil },
            set: { isPresented in
                guard !isPresented else { return }
                // 보여 준 것만 지운다.
                if store.notice != nil {
                    store.notice = nil
                    return
                }
                for other in extras where other.notice != nil {
                    other.notice = nil
                    return
                }
            }
        )
    }

    @ViewBuilder
    private var placeholder: some View {
        if isEmpty {
            if isLoading {
                ProgressView("불러오는 중")
            } else if store.lastLoaded != nil {
                Text("기기가 없습니다.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// 실제 조작으로 확인되지 않은(코드 기준) 제어에 붙이는 표시.
struct UnverifiedBadge: View {
    var body: some View {
        Text("미확인")
            .font(.caption2)
            .foregroundStyle(.orange)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.orange.opacity(0.18), in: Capsule())
    }
}

/// 켜기/끄기. 누르면 PUT 1회.
struct PowerToggle: View {
    @ObservedObject var store: DeviceStore
    let device: Device
    let title: String

    var body: some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 8) {
                Text(verbatim: title)
                if !store.kind.isConfirmed(HTCommand.power) {
                    UnverifiedBadge()
                }
                if !device.isUsable {
                    Text("사용 불가")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if store.isBusy(device) {
                    ProgressView()
                }
            }
        }
        .disabled(!device.isUsable || store.isBusy(device))
    }

    private var isOn: Binding<Bool> {
        Binding(
            get: { store.value(HTCommand.power, of: device) == HTPower.on },
            set: { newValue in
                store.submit(HTCommand.power, newValue ? HTPower.on : HTPower.off, to: device)
            }
        )
    }
}

/// 현재 온도와 설정 온도. +/-로 고른 뒤 "적용"을 눌러야 PUT이 1회 나간다.
struct TemperatureControl: View {
    @ObservedObject var store: DeviceStore
    let device: Device

    @State private var draft: Int?

    var body: some View {
        if let current = store.number(HTCommand.currTemperature, of: device) {
            LabeledContent("현재 온도", value: "\(current)°")
        }
        if let target = store.number(HTCommand.setTemperature, of: device) {
            Stepper(value: selection(target), in: HT.temperatureRange) {
                HStack {
                    Text("설정 온도")
                    Spacer()
                    Text(verbatim: "\(draft ?? target)°")
                        .monospacedDigit()
                        .foregroundStyle(draft == nil ? Color.secondary : Color.accentColor)
                }
            }
            .disabled(!canChange)

            if let draft = draft, draft != target {
                Button {
                    apply(draft)
                } label: {
                    Text(verbatim: "\(draft)°로 적용")
                }
                .disabled(!canChange)
            }
        } else {
            LabeledContent("설정 온도", value: "정보 없음")
        }
    }

    private var canChange: Bool {
        device.isUsable && !store.isBusy(device)
    }

    private func selection(_ target: Int) -> Binding<Int> {
        Binding(
            get: { draft ?? target },
            set: { newValue in
                draft = (newValue == target) ? nil : newValue
            }
        )
    }

    private func apply(_ value: Int) {
        Task {
            await store.send(HTCommand.setTemperature, String(value), to: device)
            draft = nil
        }
    }
}

/// 풍량 약/중/강. 누르면 PUT 1회. 꺼져 있을 때는 고를 수 없다.
struct WindPicker: View {
    @ObservedObject var store: DeviceStore
    let device: Device

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("풍량")
            Picker("풍량", selection: selection) {
                ForEach(Wind.allCases) { wind in
                    Text(verbatim: wind.label).tag(Optional(wind))
                }
            }
            .pickerStyle(.segmented)
        }
        .disabled(!canChange)
    }

    /// 꺼져 있을 때의 `stop`처럼 세 값이 아닌 경우에는 아무것도 고르지 않은 상태로 보인다.
    private var current: Wind? {
        Wind(rawValue: store.value(HTCommand.wind, of: device) ?? "")
    }

    private var canChange: Bool {
        device.isUsable
            && !store.isBusy(device)
            && store.value(HTCommand.power, of: device) == HTPower.on
    }

    private var selection: Binding<Wind?> {
        Binding(
            get: { current },
            set: { newValue in
                guard let wind = newValue, wind != current else { return }
                store.submit(HTCommand.wind, wind.rawValue, to: device)
            }
        )
    }
}
