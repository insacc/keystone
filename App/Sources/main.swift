import AppKit

// Programmatic entry point: no storyboard, no nib. Top-level code runs on the main actor.
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.mainMenu = MainMenu.make()
app.setActivationPolicy(.regular)
app.run()
