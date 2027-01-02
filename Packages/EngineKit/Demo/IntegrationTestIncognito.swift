import EngineKitCEF
import Foundation

/// A profile without storage, beside the demo's saved one.
extension IntegrationTest {
    func incognito() async {
        let site = URL(string: "https://incognito.invalid/")!
        let normal = tab.profile.cookies
        let foldersBefore = storageFolders()
        let profile = engine.cefIncognitoProfile(id: "incognito-check")
        let page = profile.makeCEFTab(url: Bundle.main.url(forResource: "fixture", withExtension: "html"))
        await check("an incognito page loads") {
            try await waitFor("incognito page") { page.state.title == "EngineKit Fixture" && !page.state.isLoading }
            try expect(profile.isIncognito, "the profile has a storage folder")
        }
        await check("incognito and saved cookies stay apart") {
            try expect(await normal.setCookie(EngineCookie(name: "saved", value: "1", domain: "incognito.invalid"),
                                              for: site), "set the saved cookie")
            try expect(await profile.cookies.setCookie(EngineCookie(name: "private", value: "2",
                                                                    domain: "incognito.invalid"), for: site),
                       "set the incognito cookie")
            let saved = await normal.cookies(for: site).map(\.name)
            let incognito = await profile.cookies.cookies(for: site).map(\.name)
            _ = await normal.deleteCookies(for: site, named: nil)
            try expect(saved == ["saved"], "the saved profile has \(saved)")
            try expect(incognito == ["private"], "the incognito profile has \(incognito)")
        }
        await check("an incognito profile has no folder on disk") {
            let added = storageFolders().subtracting(foldersBefore)
            try expect(foldersBefore.contains("Default"), "the saved profile's folder is not in \(foldersBefore.sorted())")
            try expect(added.isEmpty, "new folders: \(added.sorted())")
        }
        await check("an incognito profile never shares a saved one's id") {
            let saved = tab.profile
            let twin = engine.cefIncognitoProfile(id: saved.id)
            try expect(twin !== saved && twin.isIncognito, "the saved profile came back")
            engine.discardProfile(id: saved.id)
            let again = engine.cefProfile(id: saved.id, storageURL: app.storage.appendingPathComponent("Default"))
            try expect(again === saved, "discarding the incognito profile lost the saved one")
        }
        await check("a discarded incognito profile comes back empty") {
            page.close()
            try await waitFor("incognito tab closed") { profile.tabs.isEmpty }
            engine.discardProfile(id: profile.id)
            let next = engine.cefIncognitoProfile(id: profile.id)
            defer { engine.discardProfile(id: next.id) }
            try expect(next !== profile, "same profile")
            let cookies = await next.cookies.cookies(for: nil)
            try expect(cookies.isEmpty, "\(cookies.count) cookies left")
        }
    }

    /// Every folder directly inside the engine's storage, empty ones too. That is the only place
    /// for a profile's folder: CEF refuses one anywhere else.
    private func storageFolders() -> Set<String> {
        let files = (try? FileManager.default.contentsOfDirectory(at: app.storage, includingPropertiesForKeys: nil)) ?? []
        return Set(files.filter(\.hasDirectoryPath).map(\.lastPathComponent))
    }
}
