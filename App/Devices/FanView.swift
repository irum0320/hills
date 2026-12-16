import SwiftUI

/// 환기. 켜기/끄기와 풍량 모두 확인됨. (문서 4.9절)
struct FanView: View {
    @ObservedObject var store: DeviceStore
    let isActive: Bool

    var body: some View {
        DeviceScreen(store: store, isActive: isActive) {
            ForEach(store.devices) { device in
                Section {
                    PowerToggle(store: store, device: device, title: "전원")
                    WindPicker(store: store, device: device)
                } header: {
                    Text(verbatim: device.fullName)
                } footer: {
                    Text("풍량은 켜져 있을 때 바꿀 수 있습니다.")
                }
            }
        }
    }
}
