// Standalone WebKit host to isolate the offline test from unrelated browser tabs.
import AppKit
import WebKit

@main
@MainActor
final class Fixture: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    static func main() {
        let application = NSApplication.shared
        let delegate = Fixture()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { application.run() }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let rect = NSRect(x: 0, y: 0, width: 900, height: 620)
        let web = WKWebView(frame: rect)
        window = NSWindow(contentRect: rect, styleMask: [.titled,.closable,.resizable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Lumare Audio Test"
        window.contentView = web
        window.center()
        window.makeKeyAndOrderFront(nil)
        let file = URL(fileURLWithPath: CommandLine.arguments[1])
        web.loadFileURL(file, allowingReadAccessTo: file)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
