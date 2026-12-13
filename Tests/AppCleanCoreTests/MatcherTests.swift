import Foundation
import Testing
@testable import AppCleanCore

private let spotify = AppIdentity(
    bundleID: "com.spotify.client",
    name: "Spotify",
    executableName: "Spotify",
    teamID: "2FNC3A47ZF",
    embeddedBundleIDs: ["com.spotify.client.helper"]
)

private func match(_ name: String, _ app: AppIdentity = spotify) -> MatchEvidence? {
    Matcher.match(entryName: name, app: app)
}

@Suite struct MatcherTests {
    @Test func exactBundleIDIsHigh() {
        #expect(match("com.spotify.client") == MatchEvidence(kind: .exactBundleID, confidence: .high))
    }

    @Test func bundleIDIsCaseInsensitive() {
        #expect(match("COM.Spotify.Client")?.confidence == .high)
    }

    @Test(arguments: ["com.spotify.client.plist", "com.spotify.client.savedState",
                      "com.spotify.client.binarycookies", "com.spotify.client.ShipIt", "com.spotify.client.sfl3",
                      "com.spotify.client.0A1B2C3D-4E5F-6789-ABCD-EF0123456789.plist"])
    func knownSuffixesAreHigh(name: String) {
        #expect(match(name) == MatchEvidence(kind: .bundleIDFile, confidence: .high))
    }

    @Test func embeddedHelperIsHigh() {
        #expect(match("com.spotify.client.helper") == MatchEvidence(kind: .embeddedBundleID, confidence: .high))
        #expect(match("com.spotify.client.helper.plist") == MatchEvidence(kind: .embeddedBundleID, confidence: .high))
    }

    @Test func unknownDescendantIsMediumNotHigh() {
        // could be a sibling app from the same vendor (e.g. com.google.Chrome.canary)
        #expect(match("com.spotify.client.beta") == MatchEvidence(kind: .bundleIDDescendant, confidence: .medium))
    }

    @Test(arguments: ["com.spotify.clientx", "com.spotify.client-old", "com.spotify.clien", "xcom.spotify.client"])
    func undelimitedPrefixIsRejected(name: String) {
        #expect(match(name) == nil)
    }

    @Test func teamIDGroupIsMedium() {
        #expect(match("2FNC3A47ZF.com.spotify.shared") == MatchEvidence(kind: .teamIDPrefixed, confidence: .medium))
    }

    @Test func missingTeamIDNeverMatches() {
        let unsigned = AppIdentity(bundleID: "com.spotify.client", name: "Spotify", executableName: nil, teamID: nil)
        #expect(match("2FNC3A47ZF.com.spotify.shared", unsigned) == nil)
    }

    @Test func appNameIsLow() {
        #expect(match("Spotify") == MatchEvidence(kind: .appName, confidence: .low))
        #expect(match("spotify") == MatchEvidence(kind: .appName, confidence: .low))
    }

    @Test func executableNameIsLow() {
        let app = AppIdentity(bundleID: "org.videolan.vlc", name: "VLC media player", executableName: "VLCPlayer", teamID: nil)
        #expect(match("VLCPlayer", app) == MatchEvidence(kind: .executableName, confidence: .low))
    }

    @Test(arguments: ["Helper", "helper", "App", "VLC", "Data", "Updater"])
    func genericOrShortNamesAreRejected(name: String) {
        let app = AppIdentity(bundleID: "com.example.x", name: name, executableName: name, teamID: nil)
        #expect(match(name, app) == nil)
    }

    @Test func unrelatedNameIsNil() {
        #expect(match("com.apple.Safari") == nil)
        #expect(match("Spotify Helper") == nil)
    }

    @Test func emptyOrDotNamesAreNil() {
        #expect(match("") == nil)
        #expect(match(".") == nil)
        #expect(match("..") == nil)
    }
}
