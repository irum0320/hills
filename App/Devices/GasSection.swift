import SwiftUI

/// 가스 밸브. 상태를 보여 주고 잠그기만 한다. 웹도 잠그기만 허용한다. (문서 4.7절, 6장)
/// 상태 항목(`power`, `gas`, `fire`)은 확인됨. 잠그기(`power`에 `off`)는 코드 기준이라 "미확인" 표시가 붙는다.
struct GasSection: View {
    @ObservedObject var store: DeviceStore

    var body: some View {
        ForEach(store.devices) { device in
            Section {
                GasRows(store: store, device: device)
            } header: {
                Text(verbatim: device.fullName.isEmpty ? DeviceKind.gas.title : device.fullName)
            }
        }
    }
}

private struct GasRows: View {
    @ObservedObject var store: DeviceStore
    let device: Device

    @State private var isConfirming = false

    var body: some View {
        LabeledContent("밸브", value: valveText)

        if store.value(HTCommand.gas, of: device) == HTDetection.detected {
            Label("가스가 감지됐습니다", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        }
        if store.value(HTCommand.fire, of: device) == HTDetection.detected {
            Label("화재가 감지됐습니다", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        }

        Button {
            isConfirming = true
        } label: {
            HStack(spacing: 8) {
                Text("가스 잠그기")
                UnverifiedBadge()
                Spacer()
                if store.isBusy(device) {
                    ProgressView()
                }
            }
        }
        // 열려 있다고 읽힐 때만 누를 수 있다. 상태를 모르면 보내지 않는다.
        .disabled(!device.isUsable || store.isBusy(device) || device.value(of: HTCommand.power) != HTPower.on)
        .alert("가스 밸브를 잠글까요?", isPresented: $isConfirming) {
            Button("잠그기", role: .destructive) {
                store.submit(HTCommand.power, HTPower.off, to: device)
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("잠그기 요청을 한 번 보냅니다. 이 앱에서는 다시 열 수 없습니다.")
        }
    }

    /// `power`가 `on`이면 밸브가 열린 것이다. (확인됨, 문서 4.5절)
    /// 보내는 중인 값이 아니라 서버가 준 값으로 보여 준다. 잠겼다고 확인되기 전에 "잠김"으로 보이면 안 된다.
    private var valveText: String {
        let confirmed = device.value(of: HTCommand.power)
        if confirmed == HTPower.on {
            return "열림"
        }
        if confirmed == HTPower.off {
            return "잠김"
        }
        return confirmed ?? "정보 없음"
    }
}
