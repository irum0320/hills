import SwiftUI

/// 조명. 방(`deviceLocation`)별로 묶어 보여 준다. 맨 위에 엘리베이터 호출 버튼이 있다.
struct LightsView: View {
    @ObservedObject var store: DeviceStore
    let isActive: Bool

    private struct Room: Identifiable {
        let name: String
        let devices: [Device]

        var id: String {
            name
        }
    }

    var body: some View {
        DeviceScreen(store: store, isActive: isActive) {
            ElevatorSection()
            ForEach(rooms) { room in
                Section {
                    ForEach(room.devices) { device in
                        PowerToggle(store: store, device: device, title: device.shortName)
                    }
                } header: {
                    header(for: room)
                }
            }
        }
    }

    /// 서버가 준 순서를 지키면서 방별로 묶는다.
    private var rooms: [Room] {
        var order: [String] = []
        var grouped: [String: [Device]] = [:]
        for device in store.devices {
            let name = device.deviceLocation.isEmpty ? "기타" : device.deviceLocation
            if grouped[name] == nil {
                order.append(name)
            }
            grouped[name, default: []].append(device)
        }
        return order.map { Room(name: $0, devices: grouped[$0] ?? []) }
    }

    /// 방 이름과 "이 방 켜기/끄기". 상태가 다른 조명에만 순서대로 요청을 보낸다.
    private func header(for room: Room) -> some View {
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
