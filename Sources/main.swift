import AppKit

@main
@MainActor
struct AnkiNowEntry {
    static let controller = AppController()

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = controller
        app.run()
    }
}
