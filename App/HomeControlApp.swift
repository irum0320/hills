import SwiftUI

@main
struct HomeControlApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .environmentObject(model.session)
                .environmentObject(model.log)
                .environmentObject(model.hills)
        }
    }
}

/// 앱 전체에서 하나씩만 두는 객체를 만들고 서로 이어 준다.
@MainActor
final class AppModel: ObservableObject {
    let log: RequestLog
    let session: SessionStore
    let client: HTClient
    /// 마이 힐스(엘리베이터 호출). HT 로그인과는 따로다.
    let hills: HillsStore
    let lights: DeviceStore
    let heating: DeviceStore
    let aircons: DeviceStore
    let fans: DeviceStore
    let sockets: DeviceStore
    let gas: DeviceStore
    let switches: DeviceStore

    init() {
        let log = RequestLog()
        let session = SessionStore()
        let client = HTClient(session: session, log: log)
        self.log = log
        self.session = session
        self.client = client
        hills = HillsStore(log: log)
        lights = DeviceStore(kind: .light, client: client)
        heating = DeviceStore(kind: .heating, client: client)
        aircons = DeviceStore(kind: .aircon, client: client)
        fans = DeviceStore(kind: .fan, client: client)
        sockets = DeviceStore(kind: .wallsocket, client: client)
        gas = DeviceStore(kind: .gas, client: client)
        switches = DeviceStore(kind: .multiSwitch, client: client)
    }

    func logout() async {
        await session.logout()
        for store in [lights, heating, aircons, fans, sockets, gas, switches] {
            store.reset()
        }
    }
}

enum AppTab: Hashable {
    case light
    case heating
    /// 에어컨과 환기.
    case aircon
    case socket
    case settings
}

/// 로그인이 필요하면 로그인 화면(`LoginGate`)을, 아니면 탭 화면을 보여 준다.
struct RootView: View {
    let model: AppModel

    @EnvironmentObject private var session: SessionStore
    /// 로그인 화면을 다녀와도 보던 탭으로 돌아오게 여기서 들고 있는다.
    @State private var tab = AppTab.light

    var body: some View {
        Group {
            if !session.isReady {
                ProgressView()
            } else if session.needsLogin {
                LoginGate(client: model.client)
            } else {
                MainTabView(model: model, tab: $tab)
            }
        }
        .task {
            await session.bootstrap()
        }
    }
}

/// 보이는 탭만 목록을 읽는다. iPhone은 탭을 5개까지만 한 줄에 보여 주므로 환기는 에어컨 탭에 같이 둔다.
struct MainTabView: View {
    let model: AppModel
    @Binding var tab: AppTab

    var body: some View {
        TabView(selection: $tab) {
            LightsView(store: model.lights, gas: model.gas, switches: model.switches, isActive: tab == .light)
                .tabItem {
                    Label(DeviceKind.light.title, systemImage: DeviceKind.light.symbol)
                }
                .tag(AppTab.light)

            HeatingView(store: model.heating, isActive: tab == .heating)
                .tabItem {
                    Label(DeviceKind.heating.title, systemImage: DeviceKind.heating.symbol)
                }
                .tag(AppTab.heating)

            AirconView(store: model.aircons, fans: model.fans, isActive: tab == .aircon)
                .tabItem {
                    Label(AirconView.title, systemImage: DeviceKind.aircon.symbol)
                }
                .tag(AppTab.aircon)

            WallSocketView(store: model.sockets, isActive: tab == .socket)
                .tabItem {
                    Label(DeviceKind.wallsocket.title, systemImage: DeviceKind.wallsocket.symbol)
                }
                .tag(AppTab.socket)

            SettingsView(model: model)
                .tabItem {
                    Label("설정", systemImage: "gearshape")
                }
                .tag(AppTab.settings)
        }
    }
}
