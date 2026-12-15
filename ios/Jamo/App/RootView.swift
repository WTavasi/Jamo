import SwiftUI

/// The four tabs plus the system search tab (DESIGN.md §14.7).
/// Tabs are for navigation only; actions live inside each tab.
enum AppTab: String, CaseIterable, Hashable, Sendable {
    case home, accounts, activity, invest, search

    var title: LocalizedStringResource {
        switch self {
        case .home: "Home"
        case .accounts: "Accounts"
        case .activity: "Activity"
        case .invest: "Invest"
        case .search: "Search"
        }
    }

    var systemImage: String {
        switch self {
        case .home: "house.fill"
        case .accounts: "wallet.bifold.fill"
        case .activity: "list.bullet.rectangle.fill"
        case .invest: "chart.line.uptrend.xyaxis"
        case .search: "magnifyingglass"
        }
    }
}

/// Chooses the screen from the session (DESIGN.md §5): welcome and sign-in, PIN setup, the
/// lock, or the app. The privacy cover sits over all of them.
struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    let session: AppSession

    var body: some View {
        Group {
            switch session.phase {
            case .signedOut: WelcomeView(session: session)
            case .needsPin: PinSetupView(session: session)
            case .locked: LockView(session: session)
            case .unlocked: MainTabsView(session: session)
            }
        }
        // DESIGN.md §5.3, §9.6: nothing readable in the app switcher.
        .privacyShield(isActive: scenePhase != .active)
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: session.didEnterBackground()
            case .active: session.didBecomeActive()
            default: break
            }
        }
    }
}

struct MainTabsView: View {
    let session: AppSession
    @State private var selection: AppTab = .home

    var body: some View {
        TabView(selection: $selection) {
            Tab(value: AppTab.home) {
                HomeView(session: session)
            } label: {
                Label(AppTab.home.title, systemImage: AppTab.home.systemImage)
            }
            Tab(value: AppTab.accounts) {
                AccountsView(session: session)
            } label: {
                Label(AppTab.accounts.title, systemImage: AppTab.accounts.systemImage)
            }
            Tab(value: AppTab.activity) {
                ActivityView(session: session)
            } label: {
                Label(AppTab.activity.title, systemImage: AppTab.activity.systemImage)
            }
            Tab(value: AppTab.invest) {
                InvestView()
            } label: {
                Label(AppTab.invest.title, systemImage: AppTab.invest.systemImage)
            }
            Tab(value: AppTab.search, role: .search) {
                SearchView()
            }
        }
        // DESIGN.md §14.11: every amount marked sensitiveAmount() is hidden while this is on.
        .redacted(reason: session.balancesHidden ? .privacy : [])
    }
}

#Preview {
    RootView(session: AppSession(api: nil))
}
