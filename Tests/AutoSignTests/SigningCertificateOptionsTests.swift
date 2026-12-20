import Foundation
import Testing
@testable import AutoSign

private func certificateRecord(device: String, hash: String, source: String? = "io.s2arm.games") -> StoreRecord {
    let app = StoreApp(id: UUID().uuidString, deviceUDID: device, name: "S2Arm",
                       bundleIdentifier: "\(source ?? "io.s2arm.games").autosign.team", version: "1",
                       expiration: .distantFuture, refreshedAt: .now, isStore: false)
    return StoreRecord(app: app, ipaPath: "", profilePath: "", identityID: hash,
                       teamIdentifier: "TEAM", sourceBundleIdentifier: source)
}

@Test func signingCertificateOptionsPreferTheInstalledAppOverLookalikesAndUnrelatedIdentities() throws {
    let mini = AppleDevice(id: "1", udid: "tablet", name: "iPadmini8", marketingName: "iPad mini", kind: .iPad,
                           osVersion: "18", isPaired: true, developerModeEnabled: true, isConnected: true)
    let unrelated = certificateRecord(device: "phone", hash: "AAA", source: "io.s2arm.games.other")
    let installed = certificateRecord(device: mini.udid, hash: "bbb")
    let first = SigningIdentity(hash: "AAA", name: "Same Name")
    let target = SigningIdentity(hash: "BBB", name: "Same Name")
    let options = SigningCertificateOptions(records: [unrelated, installed], devices: [mini],
                                           identities: [first, target, target])
    let suggested = try #require(options.suggestedInstallation(on: "phone"))
    #expect(suggested.id == installed.app.id)
    #expect(suggested.title == "S2Arm · iPadmini8 · TEAM")
    #expect(options.identity(for: suggested) == target)
    #expect(options.identities.count == 2)
}

@Test func signingCertificateOptionsRequireExactDeviceAndIdentityWhenMultipleAppsArePresent() throws {
    let mini = certificateRecord(device: "tablet", hash: "AAA", source: nil)
    let phone = certificateRecord(device: "phone", hash: "BBB")
    let options = SigningCertificateOptions(records: [mini, phone], devices: [],
                                           identities: [SigningIdentity(hash: "BBB", name: "Same Team")])
    #expect(options.suggestedInstallation(on: nil) == nil)
    #expect(options.suggestedInstallation(on: "other") == nil)
    let missing = try #require(options.suggestedInstallation(on: "tablet"))
    #expect(missing.id == mini.app.id)
    #expect(options.identity(for: missing) == nil)
    #expect(options.suggestedInstallation(on: "phone")?.id == phone.app.id)
}
