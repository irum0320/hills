import SwiftUI

/// 엘리베이터 호출 버튼. 누르면 마이 힐스 서버로 PUT 1회.
struct ElevatorSection: View {
    @EnvironmentObject private var hills: HillsStore

    var body: some View {
        Section {
            Button {
                Task {
                    await hills.callElevator()
                }
            } label: {
                HStack(spacing: 8) {
                    Label("엘리베이터 호출", systemImage: "arrow.up.arrow.down")
                    UnverifiedBadge()
                    Spacer()
                    if hills.isCalling {
                        ProgressView()
                    }
                }
            }
            .disabled(!hills.isSignedIn || hills.isCalling)

            // 결과를 먼저 본다. 로그인이 만료돼 token을 지운 경우에도 그 안내가 보이게 한다.
            if let result = hills.lastCall {
                Label {
                    Text(verbatim: result.time.formatted(date: .omitted, time: .standard) + " " + result.text)
                } icon: {
                    Image(systemName: result.succeeded ? "checkmark.circle" : "exclamationmark.triangle")
                }
                .font(.footnote)
                .foregroundStyle(result.succeeded ? Color.secondary : Color.orange)
            } else if !hills.isSignedIn {
                Text("설정에서 마이 힐스에 로그인하면 쓸 수 있습니다.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
