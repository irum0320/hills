import SwiftUI

/// 에어컨과 환기. 탭 수를 줄이려고 한 화면에 둔다.
/// 에어컨: 켜기/끄기, 풍량, 설정 온도는 확인됨. mode는 코드 기준이라 따로 표시한다. (문서 4.9절)
/// 환기: 켜기/끄기와 풍량 모두 확인됨. (문서 4.9절)
struct AirconView: View {
    @ObservedObject var store: DeviceStore
    @ObservedObject var fans: DeviceStore
    let isActive: Bool

    static let title = "에어컨·환기"

    var body: some View {
        DeviceScreen(store: store, also: fans, title: Self.title, isActive: isActive) {
            // 환기를 위에 둔다. (2026-12-16 사용자 요청)
            ForEach(fans.devices) { device in
                Section {
                    PowerToggle(store: fans, device: device, title: "전원")
                    WindPicker(store: fans, device: device)
                } header: {
                    Text(verbatim: device.fullName)
                } footer: {
                    Text("풍량은 켜져 있을 때 바꿀 수 있습니다.")
                }
            }
            ForEach(store.devices) { device in
                Section {
                    PowerToggle(store: store, device: device, title: "전원")
                    TemperatureControl(store: store, device: device)
                    WindPicker(store: store, device: device)
                    AirconModeRow(store: store, device: device)
                } header: {
                    Text(verbatim: device.fullName)
                }
            }
        }
    }
}

/// 에어컨 mode. 변경은 실제로 시험된 적이 없다.
/// 웹 화면에는 냉방 버튼이 없어서 웹으로는 `cool`로 되돌릴 수 없다. 그래서 여기에는 `cool`을 넣어 둔다.
/// 보낼 값을 확인 창으로 보여 준 뒤 PUT 1회만 보낸다.
private struct AirconModeRow: View {
    @ObservedObject var store: DeviceStore
    let device: Device

    @State private var candidate: AirconMode?

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("모드")
                    UnverifiedBadge()
                }
                Text("변경은 시험된 적이 없습니다 (문서 4.9절)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                ForEach(AirconMode.allCases) { mode in
                    Button {
                        candidate = mode
                    } label: {
                        Text(verbatim: "\(mode.label) (\(mode.rawValue))")
                    }
                }
            } label: {
                Text(verbatim: AirconMode.title(for: store.value(HTCommand.mode, of: device)))
            }
            .disabled(!device.isUsable || store.isBusy(device))
        }
        .alert("모드를 바꿀까요?", isPresented: candidateIsPresented, presenting: candidate) { mode in
            Button("보내기") {
                store.submit(HTCommand.mode, mode.rawValue, to: device)
            }
            Button("취소", role: .cancel) {}
        } message: { mode in
            Text(verbatim: "mode=\(mode.rawValue) (\(mode.label)) 요청을 한 번 보냅니다.\n이 제어는 실제로 시험된 적이 없습니다. 결과는 보낸 뒤의 상태로 확인합니다.")
        }
    }

    private var candidateIsPresented: Binding<Bool> {
        Binding(
            get: { candidate != nil },
            set: { isPresented in
                if !isPresented {
                    candidate = nil
                }
            }
        )
    }
}
