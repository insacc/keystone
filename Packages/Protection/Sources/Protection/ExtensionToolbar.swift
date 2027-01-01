import AppShell
import SwiftUI

struct ExtensionToolbar: View {
    let controller: ExtensionsController
    let popup: ExtensionPopupController
    private var actions: [ExtensionAction] { controller.actions }

    var body: some View {
        Group {
            if let first = actions.first {
                HStack(spacing: 2) {
                    Button { popup.activate(first) } label: {
                        Image(nsImage: Self.icon(first)).resizable().scaledToFit()
                            .frame(width: 16, height: 16).frame(width: 20, height: 20)
                    }
                    .buttonStyle(.chrome)
                    .help(first.title)
                    .accessibilityLabel(first.title)
                    if actions.count > 1 {
                        ExtensionOverflow(actions: actions.dropFirst(), popup: popup)
                            .frame(width: 18, height: 20)
                    }
                }
                .fixedSize()
                .layoutPriority(1)
            }
        }
    }

    fileprivate static func icon(_ action: ExtensionAction) -> NSImage {
        if let data = action.icon, let resource = NSImage(data: data), resource.isValid {
            resource.size = NSSize(width: 16, height: 16)
            return resource
        }
        return NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: nil) ?? NSImage()
    }
}

// Build a fresh menu per opening so cancelling it also discards its toggle state.
private struct ExtensionOverflow: NSViewRepresentable {
    let actions: ArraySlice<ExtensionAction>
    let popup: ExtensionPopupController

    func makeNSView(context: Context) -> OverflowButton {
        let button = OverflowButton()
        button.isBordered = false
        button.title = ""
        button.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)
        button.toolTip = "More extensions"
        button.setAccessibilityLabel(button.toolTip)
        button.target = button
        button.action = #selector(OverflowButton.showActions)
        button.sendAction(on: .leftMouseDown)
        return button
    }

    func updateNSView(_ button: OverflowButton, context: Context) {
        button.overflow = self
    }

    final class OverflowButton: NSButton {
        var overflow: ExtensionOverflow?

        @objc func showActions() {
            guard let overflow else { return }
            let select = overflow.popup.overflowSelection(for: NSApp.currentEvent)
            let menu = NSMenu()
            for action in overflow.actions {
                let item = ClosureMenuItem(title: action.title) { select(action) }
                item.image = ExtensionToolbar.icon(action)
                menu.addItem(item)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.maxY : 0), in: self)
        }
    }
}
