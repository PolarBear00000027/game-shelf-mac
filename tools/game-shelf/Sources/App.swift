import SwiftUI

@main
struct GameShelfApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var library: Library
    @StateObject private var runner: Runner

    init() {
        let library = Library()
        _library = StateObject(wrappedValue: library)
        _runner = StateObject(wrappedValue: Runner(library: library))
    }

    var body: some Scene {
        Window("Game Shelf", id: "shelf") {
            ContentView().environmentObject(library).environmentObject(runner)
        }
        .defaultSize(width: 1040, height: 760)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(replacing: .newItem) {
                AddCommands().environmentObject(library).environmentObject(runner)
            }
        }
    }
}

/// Closing the window quits the app. Games keep running: they do not depend on it.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
