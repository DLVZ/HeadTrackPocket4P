import SwiftUI

@main
struct HeadTrackApp: App {
    @StateObject private var log: LogBus
    @StateObject private var settings: SettingsStore
    @StateObject private var link: PocketLink
    @StateObject private var engine: HeadTrackEngine

    @MainActor
    init() {
        let log = LogBus()
        let settings = SettingsStore()
        let link = PocketLink(log: log)
        let engine = HeadTrackEngine(settings: settings, link: link, log: log)
        _log = StateObject(wrappedValue: log)
        _settings = StateObject(wrappedValue: settings)
        _link = StateObject(wrappedValue: link)
        _engine = StateObject(wrappedValue: engine)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(log)
                .environmentObject(settings)
                .environmentObject(link)
                .environmentObject(engine)
        }
    }
}
