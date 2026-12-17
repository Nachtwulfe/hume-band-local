import SwiftUI

struct RootView: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        TabView {
            TodayView()
                .tabItem { Label("Today", systemImage: "heart.text") }
            HistoryView()
                .tabItem { Label("History", systemImage: "chart.bar.xaxis") }
            SleepView()
                .tabItem { Label("Sleep", systemImage: "bed.double") }
            InsightsView()
                .tabItem { Label("Insights", systemImage: "sparkles") }
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .tint(Theme.cyan)
        .background(Theme.bg.ignoresSafeArea())
    }
}
