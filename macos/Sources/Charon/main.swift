import AppKit

// AppKit tient l'app, SwiftUI dessine la fenêtre. Avec `App` et `WindowGroup`, chaque
// .syx ouvert depuis le Finder ferait apparaître une fenêtre de plus.
let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApplication.shared.run()
