import Testing
@testable import AccountSwitch

@Test @MainActor func storefrontLabelsRetainLegacySearch() throws {
    let catalog = StorefrontCatalog.shared
    for (code, previous) in [("MO", "澳门"), ("HK", "香港"), ("TW", "台湾")] {
        let item = try #require(catalog.regions.first { $0.code == code })
        #expect(item.name == "中国" + previous)
        #expect(item.matches(previous))
        #expect(catalog.regionCode(for: previous) == code)
        #expect(catalog.regionCode(for: item.name) == code)
    }
}
