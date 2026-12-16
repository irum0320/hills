import SwiftUI

/// 난방. 설정 온도는 확인됨, 켜기/끄기는 코드 기준이라 "미확인" 표시가 붙는다. (문서 4.5절)
struct HeatingView: View {
    @ObservedObject var store: DeviceStore
    let isActive: Bool

    var body: some View {
        DeviceScreen(store: store, isActive: isActive) {
            ForEach(store.devices) { device in
                Section {
                    PowerToggle(store: store, device: device, title: "난방")
                    TemperatureControl(store: store, device: device)
                } header: {
                    Text(verbatim: device.fullName)
                }
            }
        }
    }
}
