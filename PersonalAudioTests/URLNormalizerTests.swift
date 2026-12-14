import Foundation
import Testing
@testable import PersonalAudio

struct URLNormalizerTests {
    @Test func addsHTTPForIPAddresses() {
        #expect(URLNormalizer.normalize("100.64.0.5:13378")?.absoluteString == "http://100.64.0.5:13378")
        #expect(URLNormalizer.normalize("192.168.1.20:13378/")?.absoluteString == "http://192.168.1.20:13378")
    }

    @Test func addsHTTPSForDomains() {
        #expect(URLNormalizer.normalize("abs.example.com")?.absoluteString == "https://abs.example.com")
    }

    @Test func keepsExplicitSchemeAndSubpath() {
        #expect(URLNormalizer.normalize("  http://Example.com/audiobookshelf/  ")?.absoluteString == "http://example.com/audiobookshelf")
    }

    @Test func singleLabelHostsUseHTTP() {
        #expect(URLNormalizer.normalize("nas:13378")?.absoluteString == "http://nas:13378")
        #expect(URLNormalizer.normalize("server.local")?.absoluteString == "http://server.local")
    }

    @Test func rejectsGarbage() {
        #expect(URLNormalizer.normalize("") == nil)
        #expect(URLNormalizer.normalize("ftp://example.com") == nil)
        #expect(URLNormalizer.normalize("not a url") == nil)
    }

    @Test func appendsAPIPathsUnderSubpath() {
        let base = URL(string: "https://example.com/abs")!
        #expect(base.appendingAPIPath("api/libraries").absoluteString == "https://example.com/abs/api/libraries")
        #expect(base.appendingAPIPath("/status").absoluteString == "https://example.com/abs/status")
    }

    @Test func filterValuesAreBase64WithoutPadding() {
        #expect(API.filterValue(group: "progress", value: "in-progress") == "progress.aW4tcHJvZ3Jlc3M")
    }
}

struct AddressLabelerTests {
    @Test func recognizesTailscaleAddresses() {
        #expect(AddressLabeler.suggestedLabel(for: URL(string: "http://100.101.102.103:13378")!, isPrimary: false) == "Tailscale")
        #expect(AddressLabeler.suggestedLabel(for: URL(string: "https://nas.tail1234.ts.net")!, isPrimary: false) == "Tailscale")
    }

    @Test func recognizesHomeNetworkAndPublicAddresses() {
        #expect(AddressLabeler.suggestedLabel(for: URL(string: "http://192.168.1.20:13378")!, isPrimary: true) == "Home Network")
        #expect(AddressLabeler.suggestedLabel(for: URL(string: "https://abs.example.com")!, isPrimary: true) == "Primary")
        #expect(AddressLabeler.suggestedLabel(for: URL(string: "http://100.20.1.1")!, isPrimary: false) == "Backup")
    }
}
