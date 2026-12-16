import SwiftUI

// 기기 화면들이 같이 쓰는 부품.

/// 기기 탭의 공통 틀. 탭을 열 때 목록을 한 번 읽고, 당겨서 새로고침할 수 있다.
struct DeviceScreen<Content: View>: View {
    @ObservedObject private var store: DeviceStore
    private let isActive: Bool
    private let content: Content

    @Environment(\.scenePhase) private var scenePhase

    init(store: DeviceStore, isActive: Bool, @ViewBuilder content: () -> Content) {
        _store = ObservedObject(wrappedValue: store)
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
                content
                if let date = store.lastLoaded {
                    Section {
                        EmptyView()
                    } footer: {
                        Text(verbatim: "마지막 갱신 " + date.formatted(date: .omitted, time: .shortened))
                    }
                }
            }
            .navigationTitle(store.kind.title)
            .overlay {
                placeholder
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if store.isLoading {
                        ProgressView()
                    }
                }
            }
            .refreshable {
                await store.reload()
            }
        }
        // 이 탭이 보이게 되거나 앱으로 돌아왔을 때만 읽는다. 주기적으로 읽지 않는다.
        .task(id: shouldLoad) {
            if shouldLoad {
                await store.loadIfStale()
            }
        }
        .alert("알림", isPresented: noticeIsPresented) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(verbatim: store.notice ?? "")
        }
    }

    private var shouldLoad: Bool {
        isActive && scenePhase == .active
    }

    private var noticeIsPresented: Binding<Bool> {
        Binding(
            get: { store.notice != nil },
            set: { isPresented in
                if !isPresented {
                    store.notice = nil
                }
            }
        )
    }

    @ViewBuilder
    private var placeholder: some View {
        if store.devices.isEmpty {
            if store.isLoading {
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
