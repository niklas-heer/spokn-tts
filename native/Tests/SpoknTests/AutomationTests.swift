import Testing
import Foundation
@testable import Spokn

@Suite struct AutomationTests {
    @Test func parsesEveryCommand() throws {
        #expect(Automation.parse(try #require(URL(string: "spokn://read-selection"))) == .readSelection)
        #expect(Automation.parse(try #require(URL(string: "SPOKN://Read-Selection"))) == .readSelection)
        #expect(Automation.parse(try #require(URL(string: "spokn://read?text=Gr%C3%BC%C3%9Fe%20aus%20K%C3%B6ln"))) == .read("Grüße aus Köln"))
        #expect(Automation.parse(try #require(URL(string: "spokn://read?text=%20"))) == .show)
        #expect(Automation.parse(try #require(URL(string: "spokn://read"))) == .show)
        #expect(Automation.parse(try #require(URL(string: "spokn://paste"))) == .paste)
        #expect(Automation.parse(try #require(URL(string: "spokn://toggle"))) == .toggle)
        #expect(Automation.parse(try #require(URL(string: "spokn://stop"))) == .stop)
        #expect(Automation.parse(try #require(URL(string: "spokn://show"))) == .show)
        #expect(Automation.parse(try #require(URL(string: "spokn://"))) == .show)
        #expect(Automation.parse(try #require(URL(string: "spokn://check-updates"))) == .checkForUpdates)
        #expect(Automation.parse(try #require(URL(string: "spokn://speak"))) == .unknown("speak"))
    }
    @Test func ignoresOtherSchemes() throws {
        #expect(Automation.parse(try #require(URL(string: "keywink://activate"))) == nil)
        #expect(Automation.parse(try #require(URL(string: "https://example.com/read-selection"))) == nil)
    }
    @Test func updaterStartsOnlyWithHTTPSFeedAndValidKey() {
        let key = Data(repeating: 7, count: 32).base64EncodedString()
        #expect(UpdateFeed.isConfigured(["SUFeedURL": "https://github.com/niklas-heer/spokn-tts/releases/latest/download/appcast.xml", "SUPublicEDKey": key]))
        #expect(!UpdateFeed.isConfigured(["SUFeedURL": "http://github.com/x/appcast.xml", "SUPublicEDKey": key]))
        #expect(!UpdateFeed.isConfigured(["SUFeedURL": "https://github.com/x/appcast.xml", "SUPublicEDKey": "short"]))
        #expect(!UpdateFeed.isConfigured(["SUPublicEDKey": key]))
        #expect(!UpdateFeed.isConfigured([:]))
    }
}
