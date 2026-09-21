import AppKit

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
// LSUIElement behavior: Accessory app (runs in menu bar, no dock icon, no main window)
app.setActivationPolicy(.accessory)
app.run()
