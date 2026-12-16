import SwiftUI

/// 대기전력 콘센트. 방별로 묶어 보여 준다.
///
/// 상태 항목(`power`, `sleep`, `currentWatt`)은 확인됨. (문서 4.5절)
/// - 전원: `power`에 `on`/`off`. (확인됨, 2026-12-16 기기에서 켜기와 끄기)
/// - 절전: `sleep`에 `on`/`off`. 웹 코드에는 제어 정의가 없었지만 기기에서 바뀌고 유지됐다. (확인됨, 2026-12-16)
///   상태 값이 `on`이나 `off`로 읽힐 때만 스위치를 보여 준다.
/// 방 단위로 한꺼번에 끄는 버튼은 두지 않는다. 끄면 꽂힌 기기의 전원이 끊기기 때문이다. (문서 7장)
struct WallSocketView: View {
    @ObservedObject var store: DeviceStore
    let isActive: Bool

    var body: some View {
        DeviceScreen(store: store, isActive: isActive) {
            ForEach(DeviceRoom.group(store.devices)) { room in
                Section {
                    ForEach(room.devices) { device in
                        SocketPowerRow(store: store, device: device)
                        SocketSleepRow(store: store, device: device)
                    }
                } header: {
                    Text(verbatim: room.name)
                }
            }
        }
    }
}

/// 콘센트 전원. 켜기는 바로, 끄기는 확인 창을 거쳐 PUT 1회.
private struct SocketPowerRow: View {
    @ObservedObject var store: DeviceStore
    let device: Device

    @State private var isConfirmingOff = false

    var body: some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(verbatim: device.shortName)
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
                if let watt = wattText {
                    Text(verbatim: watt)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .disabled(!device.isUsable || store.isBusy(device))
        .alert("콘센트를 끌까요?", isPresented: $isConfirmingOff) {
            Button("끄기", role: .destructive) {
                store.submit(HTCommand.power, HTPower.off, to: device)
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text(verbatim: "\(device.fullName)에 꽂힌 기기의 전원이 끊깁니다. 요청을 한 번 보냅니다.")
        }
    }

    /// 현재 사용량. 단위는 이름(`currentWatt`)으로 미룬 W다.
    private var wattText: String? {
        guard let watt = store.value(HTCommand.currentWatt, of: device), !watt.isEmpty else {
            return nil
        }
        return "현재 \(watt) W"
    }

    private var isOn: Binding<Bool> {
        Binding(
            get: { store.value(HTCommand.power, of: device) == HTPower.on },
            set: { newValue in
                if newValue {
                    store.submit(HTCommand.power, HTPower.on, to: device)
                } else {
                    // 아직 보내지 않는다. 스위치는 상태 값을 따라 켜진 모습으로 돌아간다.
                    isConfirmingOff = true
                }
            }
        )
    }
}

/// 콘센트 절전. 누르면 PUT 1회.
private struct SocketSleepRow: View {
    @ObservedObject var store: DeviceStore
    let device: Device

    var body: some View {
        if current == HTPower.on || current == HTPower.off {
            Toggle(isOn: isOn) {
                HStack(spacing: 8) {
                    Text("절전")
                    if !store.kind.isConfirmed(HTCommand.sleep) {
                        UnverifiedBadge()
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            .disabled(!device.isUsable || store.isBusy(device))
        } else {
            // 모르는 값이면 보여 주기만 한다. 추측한 값을 보내지 않는다.
            LabeledContent("절전", value: current ?? "정보 없음")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var current: String? {
        store.value(HTCommand.sleep, of: device)
    }

    private var isOn: Binding<Bool> {
        Binding(
            get: { current == HTPower.on },
            set: { newValue in
                store.submit(HTCommand.sleep, newValue ? HTPower.on : HTPower.off, to: device)
            }
        )
    }
}
