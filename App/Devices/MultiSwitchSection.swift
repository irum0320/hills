import SwiftUI

/// 일괄 스위치. 조명 탭 맨 아래에 둔다. (2026-12-16 사용자 요청)
///
/// - 상태 `light`는 `on`이면 소등, `off`면 점등이다. (확인됨, 문서 4.5절)
/// - 제어는 `switches/{id}`에 `light`를 `on`(소등) 또는 `off`(해제)로 보낸다. 문서 4.10절의 후보이고
///   보내 본 적이 없어서 "미확인" 표시가 붙는다. 웹 코드는 같은 주소에 `power`를 보내게 돼 있어 다를 수 있다.
/// - 같은 기기의 `gas` 항목은 보여 주지도 보내지도 않는다. 가스는 `GasSection`이 잠그기만 한다.
/// - 상태가 읽힐 때만, 지금과 다른 쪽 버튼만 누를 수 있다. 확인 창 뒤에 PUT 1회다.
struct MultiSwitchSection: View {
    @ObservedObject var store: DeviceStore

    var body: some View {
        ForEach(store.devices) { device in
            Section {
                MultiSwitchRows(store: store, device: device)
            } header: {
                Text("일괄 소등")
            } footer: {
                Text("보낸 뒤 조명 목록은 당겨서 새로고침하면 다시 읽습니다.")
            }
        }
    }
}

private struct MultiSwitchRows: View {
    @ObservedObject var store: DeviceStore
    let device: Device

    /// 확인 창에 올린, 보낼 값.
    @State private var candidate: String?

    var body: some View {
        LabeledContent("상태", value: stateText)

        Button {
            candidate = HTPower.on
        } label: {
            HStack(spacing: 8) {
                Text("일괄 소등")
                UnverifiedBadge()
                Spacer()
                if store.isBusy(device) {
                    ProgressView()
                }
            }
        }
        .disabled(!canSend || confirmed != HTPower.off)

        Button {
            candidate = HTPower.off
        } label: {
            HStack(spacing: 8) {
                Text("일괄 소등 해제")
                UnverifiedBadge()
            }
        }
        .disabled(!canSend || confirmed != HTPower.on)
        .alert("일괄 스위치", isPresented: candidateIsPresented, presenting: candidate) { value in
            Button("보내기") {
                store.submit(HTCommand.light, value, to: device)
            }
            Button("취소", role: .cancel) {}
        } message: { value in
            Text(verbatim: Self.question(for: value))
        }
    }

    /// 서버가 준 값. 보내는 중인 값은 섞지 않는다.
    private var confirmed: String? {
        device.value(of: HTCommand.light)
    }

    private var canSend: Bool {
        device.isUsable && !store.isBusy(device)
    }

    private var stateText: String {
        if confirmed == HTPower.on {
            return "소등"
        }
        if confirmed == HTPower.off {
            return "점등"
        }
        return confirmed ?? "정보 없음"
    }

    private static func question(for value: String) -> String {
        let action = value == HTPower.on
            ? "일괄 소등 요청을 한 번 보냅니다. 집 안의 조명이 꺼집니다."
            : "일괄 소등을 해제하는 요청을 한 번 보냅니다."
        return action + "\n이 제어는 실제로 시험된 적이 없습니다. 결과는 보낸 뒤의 상태로 확인합니다."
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
