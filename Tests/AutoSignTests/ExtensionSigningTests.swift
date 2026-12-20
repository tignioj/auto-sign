import AutoSignLocalization
import Foundation
import Testing
@testable import AutoSign

private struct ExtensionFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let originalID = "org.example.reader"
    let installedID = "org.example.reader.autosign.team"
    var app: URL { directory.appendingPathComponent("Payload/Game.app") }
    var widget: URL { app.appendingPathComponent("PlugIns/Today.appex") }

    func makeBundle(_ url: URL, id: String, point: String? = nil) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleExecutable": "Fixture",
                                  "CFBundlePackageType": point == nil ? "APPL" : "XPC!",
                                  "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0"]
        if let point { info["NSExtension"] = ["NSExtensionPointIdentifier": point] }
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
        try data.write(to: url.appendingPathComponent("Info.plist"))
        // Sign a disposable Mach-O copy ad hoc. No account or device is involved.
        let executable = url.appendingPathComponent("Fixture")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    }

    func create() throws {
        try makeBundle(app, id: originalID)
        try makeBundle(widget, id: originalID + ".today", point: "com.apple.widgetkit-extension")
    }

    func profile(_ appID: String, team: String = "TEAM", cert: String = "-", device: String = "phone",
                 expiration: Date = .distantFuture, memory: Bool? = nil) -> ProvisioningProfile {
        var entitlements = ["application-identifier": AnySendable(value: appID)]
        if let memory { entitlements[IncreasedMemoryLimit.key] = AnySendable(value: memory) }
        return ProvisioningProfile(name: "Fixture", uuid: "Fixture", expirationDate: expiration,
            applicationIdentifier: appID, teamIdentifier: team, provisionedDevices: [device],
            provisionsAllDevices: false, entitlements: entitlements,
            signingCertificateHashes: [cert])
    }

    func sign(_ mode: ExtensionSigningMode = .mainOnly, wildcard: Bool = false,
              provision: (String) async throws -> (URL, ProvisioningProfile) = { _ in
                  Issue.record("Unexpected extension profile request")
                  throw CocoaError(.fileNoSuchFile)
              }) async throws -> [String] {
        let appID = wildcard ? "TEAM.org.example.*" : "TEAM." + installedID
        let file = directory.appendingPathComponent("test.mobileprovision")
        try Data("Fixture".utf8).write(to: file)
        return try await SigningService.signApplication(at: app, originalID: originalID, installedID: installedID,
            in: directory, profile: profile(appID), profileURL: file, identity: .init(hash: "-", name: "Ad hoc"),
            deviceUDID: "phone", extensionMode: mode, stageChanged: { _, _ in }, provision: provision).extensionIDs
    }
}

@Test(arguments: [true, false])
func signedMemoryPermissionIsOptInAndRestrictedToTheMainApp(enabled: Bool) async throws {
    let fixture = ExtensionFixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    try fixture.create()
    let file = fixture.directory.appendingPathComponent("test.mobileprovision")
    try Data("Fixture".utf8).write(to: file)
    let profile = fixture.profile("TEAM.org.example.*", memory: true)
    let result = try await SigningService.signApplication(at: fixture.app, originalID: fixture.originalID,
        installedID: fixture.installedID, in: fixture.directory, profile: profile, profileURL: file,
        identity: .init(hash: "-", name: "Ad hoc"), deviceUDID: "phone", extensionMode: .includeAll,
        increasedMemoryLimit: enabled, stageChanged: { _, _ in }, provision: { _ in throw CocoaError(.fileNoSuchFile) })
    #expect(IncreasedMemoryLimit.isSigned(in: result.entitlements) == enabled)
    for bundle in [fixture.app, fixture.widget] {
        let actual = fixture.directory.appendingPathComponent("readback-\(bundle.lastPathComponent).plist")
        _ = try await ProcessRunner.checked("/usr/bin/codesign",
            ["--display", "--entitlements", actual.path, "--xml", bundle.path], context: "Read signature")
        let plist = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: actual), format: nil) as? [String: Any])
        let expected = enabled && bundle == fixture.app
        #expect((plist[IncreasedMemoryLimit.key] as? Bool) == (expected ? true : nil))
        #expect(plist["application-identifier"] as? String == "TEAM." + fixture.installedID + (bundle == fixture.app ? "" : ".today"))
    }
}

@Test(arguments: [nil, false] as [Bool?])
func missingMemoryPermissionStopsBeforeAnyBundleMutation(memory: Bool?) async throws {
    let fixture = ExtensionFixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    try fixture.create()
    let file = fixture.directory.appendingPathComponent("test.mobileprovision")
    let profile = fixture.profile("TEAM." + fixture.installedID, memory: memory)
    await #expect(throws: AutoSignError.self) {
        try await SigningService.signApplication(at: fixture.app, originalID: fixture.originalID,
            installedID: fixture.installedID, in: fixture.directory, profile: profile, profileURL: file,
            identity: .init(hash: "-", name: "Ad hoc"), deviceUDID: "phone",
            increasedMemoryLimit: true, stageChanged: { _, _ in }, provision: { _ in throw CocoaError(.fileNoSuchFile) })
    }
    #expect(FileManager.default.fileExists(atPath: fixture.widget.path))
}

@Test func mainOnlyDetectsEveryExtensionAndPreservesTheOriginalIPA() async throws {
    let fixture = ExtensionFixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    try fixture.create()
    let share = fixture.app.appendingPathComponent("PlugIns/Widget.appex")
    let xpc = fixture.app.appendingPathComponent("XPCServices/Audio.xpc")
    let extra = fixture.app.appendingPathComponent("Extensions/Offline.appex")
    try fixture.makeBundle(share, id: fixture.originalID + ".widget", point: "com.apple.share-services")
    try fixture.makeBundle(xpc, id: fixture.originalID + ".audio")
    try fixture.makeBundle(extra, id: fixture.originalID + ".offline", point: "com.apple.widget-extension")
    let library = fixture.widget.appendingPathComponent("Frameworks/private.dylib")
    try FileManager.default.createDirectory(at: library.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("must never be signed".utf8).write(to: library)
    let ipa = fixture.directory.appendingPathComponent("Original.ipa")
    _ = try await ProcessRunner.checked("/usr/bin/ditto", ["-c", "-k", "--keepParent",
        fixture.directory.appendingPathComponent("Payload").path, ipa.path], context: "Make test IPA")
    let original = try Data(contentsOf: ipa)
    let metadata = try await AppSourceService.packageMetadata(at: ipa, inspectExtensions: true)
    #expect(metadata.bundleIdentifier == fixture.originalID)
    let extracted = try AppExtensionInfo.scan(in: fixture.app)
    #expect(metadata.extensions.map(\.id) == extracted.map(\.id))
    #expect(metadata.extensions.count == 4)
    #expect(Set(metadata.extensions.filter(\.isWidget).map(\.bundleIdentifier)) ==
        [fixture.originalID + ".today", fixture.originalID + ".offline"])
    let ids = try await fixture.sign()
    #expect(try AppExtensionInfo.scan(in: fixture.app).isEmpty)
    #expect(ids.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: fixture.widget.path))
    #expect(try Data(contentsOf: ipa) == original)
    let plist = try Data(contentsOf: fixture.app.appendingPathComponent("Info.plist"))
    let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
    #expect(info?["CFBundleIdentifier"] as? String == fixture.installedID)
}

@Test func skipWidgetsKeepsOtherExtensionsAndUsesTheirOwnProfiles() async throws {
    let fixture = ExtensionFixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    try fixture.create()
    let share = fixture.app.appendingPathComponent("PlugIns/Widget.appex")
    try fixture.makeBundle(share, id: fixture.originalID + ".share", point: "com.apple.share-services")
    let service = fixture.app.appendingPathComponent("XPCServices/Audio.xpc")
    try fixture.makeBundle(service, id: fixture.originalID + ".audio")
    try fixture.makeBundle(fixture.app.appendingPathComponent("PlugIns/Another.appex"),
                           id: fixture.originalID + ".messages", point: "com.apple.widgetkit-extension")
    var requests: [String] = []
    let ids = try await fixture.sign(.skipWidgets) { id in
        requests.append(id)
        let file = fixture.directory.appendingPathComponent(id + ".mobileprovision")
        try Data(id.utf8).write(to: file)
        return (file, fixture.profile("TEAM." + id))
    }
    #expect(Set(requests) == [fixture.installedID + ".share", fixture.installedID + ".audio"])
    #expect(ids == requests)
    #expect(try Set(AppExtensionInfo.scan(in: fixture.app).map(\.bundleIdentifier)) == Set(ids))
    #expect(try Data(contentsOf: share.appendingPathComponent("embedded.mobileprovision")) == Data((fixture.installedID + ".share").utf8))
    #expect(try Data(contentsOf: service.appendingPathComponent("embedded.mobileprovision")) == Data((fixture.installedID + ".audio").utf8))
    #expect(try Data(contentsOf: fixture.app.appendingPathComponent("embedded.mobileprovision")) == Data("Fixture".utf8))
}

@Test func mainOnlyRemovesNestedCompanionsWithoutRemovingMainLibraries() async throws {
    let fixture = ExtensionFixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    try fixture.create()
    let watch = fixture.app.appendingPathComponent("Watch/Reader.app")
    try fixture.makeBundle(watch, id: fixture.originalID + ".watch")
    try fixture.makeBundle(watch.appendingPathComponent("PlugIns/Sub.appex"), id: fixture.originalID + ".watch.sub",
                           point: "com.apple.watchkit")
    try fixture.makeBundle(fixture.app.appendingPathComponent("AppClips/Preview.app"), id: fixture.originalID + ".clip")
    let library = fixture.app.appendingPathComponent("Frameworks/main.dylib")
    try FileManager.default.createDirectory(at: library.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: fixture.app.appendingPathComponent("Fixture"), to: library)
    #expect(try AppExtensionInfo.scan(in: fixture.app).count == 4)
    let ids = try await fixture.sign()
    #expect(ids.isEmpty)
    #expect(try AppExtensionInfo.scan(in: fixture.app).isEmpty)
    #expect(FileManager.default.fileExists(atPath: library.path))
}

@Test func mainOnlyNeverFollowsAnExtensionSymlink() async throws {
    let fixture = ExtensionFixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    try fixture.create()
    let outside = fixture.directory.appendingPathComponent("Outside.appex")
    try FileManager.default.moveItem(at: fixture.widget, to: outside)
    try FileManager.default.createSymbolicLink(at: fixture.widget, withDestinationURL: outside)
    await #expect(throws: CocoaError.self) { try await fixture.sign() }
    #expect(FileManager.default.fileExists(atPath: outside.appendingPathComponent("Info.plist").path))
}

@Test func includeAllRejectsUnrelatedExtensionBeforeProvisioning() async throws {
    let fixture = ExtensionFixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    try fixture.create()
    try fixture.makeBundle(fixture.app.appendingPathComponent("PlugIns/Other.appex"),
                           id: fixture.originalID + "2.other", point: "com.apple.share-services")
    await #expect(throws: AutoSignError.self) { try await fixture.sign(.includeAll) }
}

@Test(arguments: ["team", "identifier", "certificate", "device", "expiry"])
func extensionProfileMustMatchTheInstallation(mismatch: String) async throws {
    let fixture = ExtensionFixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    try fixture.create()
    do {
        _ = try await fixture.sign(.includeAll) { id in
            let profile = fixture.profile(mismatch == "identifier" ? "TEAM.org.example.other" : "TEAM." + id,
                team: mismatch == "team" ? "OTHER" : "TEAM", cert: mismatch == "certificate" ? "BAD" : "-",
                device: mismatch == "device" ? "other" : "phone",
                expiration: mismatch == "expiry" ? Date().addingTimeInterval(100) : .distantFuture)
            return (fixture.directory.appendingPathComponent("test.mobileprovision"), profile)
        }
        Issue.record("Unexpected success with mismatched profile")
    } catch AutoSignError.incompatibleProfile(let message) {
        #expect(message.contains(fixture.installedID + ".today"))
    }
}

@Test func scopedWildcardPreservesWidgetAndRebasesItsIdentifier() async throws {
    let fixture = ExtensionFixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    try fixture.create()
    let ids = try await fixture.sign(.includeAll, wildcard: true)
    let expected = fixture.installedID + ".today"
    #expect(ids == [expected])
    let info = try Data(contentsOf: fixture.widget.appendingPathComponent("Info.plist"))
    let plist = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any]
    #expect(plist?["CFBundleIdentifier"] as? String == expected)
    #expect(SigningService.expandWildcards("TEAM.org.example.*", bundleID: expected) as? String == "TEAM." + expected)
}

@Test func mainAppOnlyIsTheGlobalDefaultAndIgnoresLegacyPerAppPreferences() throws {
    let suite = "AutoSignTests.Extensions.\(UUID())"
    let preferences = try #require(UserDefaults(suiteName: suite))
    defer { preferences.removePersistentDomain(forName: suite) }
    preferences.set(false, forKey: "omitWidgets.org.example.reader")
    #expect(ExtensionSigningMode.load(from: preferences) == .mainOnly)
    preferences.set(ExtensionSigningMode.skipWidgets.rawValue, forKey: ExtensionSigningMode.preferenceKey)
    let restored = try #require(UserDefaults(suiteName: suite))
    #expect(ExtensionSigningMode.load(from: restored) == .skipWidgets)
    preferences.set("unknown", forKey: ExtensionSigningMode.preferenceKey)
    #expect(ExtensionSigningMode.load(from: preferences) == .mainOnly)
}

@Test func refreshKeepsInstalledExtensionModeAndReadsLegacyRecords() throws {
    let app = StoreApp(id: "app", deviceUDID: "phone", name: "Game", bundleIdentifier: "org.example.reader.autosign.team",
                       version: "1", expiration: Date(), refreshedAt: Date(), isStore: false)
    let entitlements = try PropertyListSerialization.data(fromPropertyList: ["get-task-allow": true], format: .xml, options: 0)
    let record = StoreRecord(app: app, ipaPath: "original.ipa", profilePath: "profile.mobileprovision", identityID: "CERT",
                             sourceBundleIdentifier: "org.example.reader", signedEntitlements: entitlements,
                             extensionBundleIdentifiers: [], extensionMode: .mainOnly)
    let data = try StoreJSON.encoder().encode(record)
    let restored = try StoreJSON.decoder().decode(StoreRecord.self, from: data)
    #expect(restored.refreshExtensionMode == .mainOnly)
    let profile = ProvisioningProfile(name: "Test", uuid: "fixture", expirationDate: .distantFuture,
        applicationIdentifier: "TEAM." + app.bundleIdentifier, teamIdentifier: "TEAM", provisionedDevices: ["phone"],
        provisionsAllDevices: false, entitlements: ["get-task-allow": .init(value: true)], signingCertificateHashes: ["CERT"])
    #expect(ProfileRefreshCompatibility.reason(record: restored, original: profile, renewed: profile) == nil)
    var legacy = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    legacy.removeValue(forKey: "extensionMode")
    legacy["extensionBundleIdentifiers"] = ["org.example.reader.share"]
    legacy["omitWidgets"] = true
    let previous = try StoreJSON.decoder().decode(StoreRecord.self, from: JSONSerialization.data(withJSONObject: legacy))
    #expect(previous.refreshExtensionMode == .skipWidgets)
    legacy.removeValue(forKey: "omitWidgets")
    let oldest = try StoreJSON.decoder().decode(StoreRecord.self, from: JSONSerialization.data(withJSONObject: legacy))
    #expect(oldest.refreshExtensionMode == .includeAll)
}
