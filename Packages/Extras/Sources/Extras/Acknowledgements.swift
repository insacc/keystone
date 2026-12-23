import AppKit
import AppShell
import Foundation

/// Help › Open-Source Licenses: the licenses bundled in the app
/// (`Contents/Resources/Acknowledgements`, filled by scripts/bundle-licenses.sh),
/// opened in a new tab.
enum Acknowledgements {
    /// The index page, if the bundle has one (test and demo builds do not).
    static func pageURL(in bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: "Acknowledgements", withExtension: "html", subdirectory: "Acknowledgements")
    }

    @MainActor
    static func register(in registry: FeatureRegistry, tabs: TabManager, bundle: Bundle = .main) {
        guard let page = pageURL(in: bundle) else { return }
        registry.commands.register(Command(id: "help.licenses", title: "Open-Source Licenses",
                                           keywords: ["license", "licenses", "acknowledgements", "credits", "about"],
                                           menu: .help, menuGroup: 2) {
            Task { _ = await tabs.openTab(page) }
        })
    }
}
