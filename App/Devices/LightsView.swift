import SwiftUI

/// 조명. 방(`deviceLocation`)별로 묶어 보여 준다. 맨 위에 엘리베이터 호출 버튼과 가스 밸브, 맨 아래에 일괄 소등이 있다.
struct LightsView: View {
    @ObservedObject var store: DeviceStore
    @ObservedObject var gas: DeviceStore
    @ObservedObject var switches: DeviceStore
    let isActive: Bool

    var body: some View {
        DeviceScreen(store: store, also: gas, and: switches, isActive: isActive) {
            ElevatorSection()
            GasSection(store: gas)
            ForEach(rooms) { room in
                Section {
                    ForEach(room.devices) { device in
                        PowerToggle(store: store, device: device, title: device.shortName)
                    }
                } header: {
                    header(for: room)
                }
            }
            MultiSwitchSection(store: switches)
        }
    }

    /// 방을 보여 줄 순서. 여기에 없는 방은 그 뒤에 서버가 준 순서로 온다. (2026-12-16 사용자 지정)
    private static let roomOrder = ["침실", "거실", "주방"]

    private var rooms: [DeviceRoom] {
        DeviceRoom.group(store.devices, first: Self.roomOrder)
    }

    /// 방 이름과 "이 방 켜기/끄기". 상태가 다른 조명에만 순서대로 요청을 보낸다.
    private func header(for room: DeviceRoom) -> some View {
        HStack(spacing: 16) {
            Text(verbatim: room.name)
            Spacer()
            if store.batchGroup == room.name {
                ProgressView()
            } else {
                Button("켜기") {
                    store.submitPower(true, group: room.name, devices: room.devices)
                }
                Button("끄기") {
                    store.submitPower(false, group: room.name, devices: room.devices)
                }
            }
        }
        .font(.subheadline)
        .textCase(nil)
        .buttonStyle(.borderless)
        .disabled(store.batchGroup != nil)
    }
}
