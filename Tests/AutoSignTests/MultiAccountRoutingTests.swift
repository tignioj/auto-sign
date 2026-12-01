import Foundation
import Testing
@testable import AutoSign

private func xcodeAccountFixture(_ root: [String: Any]) throws -> Data {
    try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
}

@Test func xcodeTeamDiscoveryKeepsBothSignedInAccountsAndIgnoresRemovedAccountCache() throws {
    let data = try xcodeAccountFixture([
        "DVTDeveloperAccountManagerAppleIDLists": [
            "IDE.Identifiers.Prod": [["identifier": "old-account"], ["identifier": "new-account"]]
        ],
        "IDEProvisioningTeamByIdentifier": [
            "old-account": [["teamID": "OLDTEAM123", "teamName": "Old account", "isFreeProvisioningTeam": true]],
            "new-account": [
                ["teamID": "NEWTEAM456", "teamName": "New account", "teamType": "Personal Team"],
                ["teamID": "SHARED1234", "teamName": "Shared team", "isFreeProvisioningTeam": false],
                ["teamID": "../invalid", "teamName": "Invalid team"]
            ],
            "removed-account": [["teamID": "REMOVED123", "teamName": "Stale cached team", "isFreeProvisioningTeam": true]]
        ]
    ])
    let teams = try XcodeSigningTeams.parse(data)
    #expect(Set(teams.map(\.id)) == ["OLDTEAM123", "NEWTEAM456", "SHARED1234"])
    #expect(teams.first(where: { $0.id == "OLDTEAM123" })?.isFree == true)
    #expect(teams.first(where: { $0.id == "NEWTEAM456" })?.isFree == true)
    #expect(teams.first(where: { $0.id == "SHARED1234" })?.isFree == false)
}

@Test func xcodeTeamDiscoveryDeduplicatesSharedTeamsAndRequiresAnAccountIndex() throws {
    let team: [String: Any] = ["teamID": "SHARED1234", "teamName": "Shared", "isFreeProvisioningTeam": false]
    let teams = try XcodeSigningTeams.parse(xcodeAccountFixture([
        "DVTDeveloperAccountManagerAppleIDLists": ["IDE.Identifiers.Prod": ["one", "two"]],
        "IDEProvisioningTeamByIdentifier": ["one": [team], "two": [team]]
    ]))
    #expect(teams.count == 1)
    #expect(teams.first?.id == "SHARED1234")

    let missingIndex = try xcodeAccountFixture(["IDEProvisioningTeamByIdentifier": ["one": [team]]])
    #expect(throws: AutoSignError.self) { try XcodeSigningTeams.parse(missingIndex) }
    let signedOut = try xcodeAccountFixture([
        "DVTDeveloperAccountManagerAppleIDLists": ["IDE.Identifiers.Prod": [String]()],
        "IDEProvisioningTeamByIdentifier": ["one": [team]]
    ])
    #expect(try XcodeSigningTeams.parse(signedOut).isEmpty)
}

@Test @MainActor func selectedXcodeTeamDoesNotFallBackToAnotherAccountAfterSignOut() throws {
    let suite = "AutoSignTests.XcodeAccountSelection.\(UUID().uuidString)"
    let preferences = try #require(UserDefaults(suiteName: suite))
    defer { preferences.removePersistentDomain(forName: suite) }
    let old = XcodeSigningTeam(id: "OLDTEAM123", name: "Old account", isFree: true)
    let new = XcodeSigningTeam(id: "NEWTEAM456", name: "New account", isFree: true)

    #expect(try XcodeSigningTeams.selectedTeam(in: [old, new], preferences: preferences) == nil)
    preferences.set(new.id, forKey: XcodeSigningTeams.selectedTeamKey)
    let reloaded = try #require(UserDefaults(suiteName: suite))
    #expect(try XcodeSigningTeams.selectedTeam(in: [old, new], preferences: reloaded) == new)
    #expect(throws: AutoSignError.self) {
        try XcodeSigningTeams.selectedTeam(in: [old], preferences: reloaded)
    }
    #expect(reloaded.string(forKey: XcodeSigningTeams.selectedTeamKey) == new.id)

    let seed = new.seedProfile
    #expect(seed.teamIdentifier == new.id)
    #expect(seed.signingCertificateHashes.isEmpty)
    #expect(seed.provisionedDevices.isEmpty)
    #expect(seed.timeToLiveDays == 7)
    let sourceID = "com.example.demo"
    #expect(StoreInstallService.newBundleIdentifier(sourceID: sourceID, seed: seed)
        != StoreInstallService.newBundleIdentifier(sourceID: sourceID, seed: old.seedProfile))
}

private let routingDevice = AppleDevice(id: "tablet-core", udid: "tablet", name: "Tablet", marketingName: "iPad", kind: .iPad,
    osVersion: "27.0", isPaired: true, developerModeEnabled: true, isConnected: true)

private func routingRecord(device: String = "tablet") -> StoreRecord {
    StoreRecord(app: StoreApp(id: "installed-\(device)", deviceUDID: device, name: "Demo",
        bundleIdentifier: "com.example.demo.autosign.oldteam123", version: "1.0",
        expiration: Date().addingTimeInterval(3_600), refreshedAt: .distantPast, isStore: false),
        ipaPath: "/saved/\(device)/original.ipa", profilePath: "/saved/\(device)/profile.mobileprovision",
        identityID: "OLD-CERTIFICATE", teamIdentifier: "OLDTEAM123", sourceBundleIdentifier: "com.example.demo")
}

@Test @MainActor func existingInstallationKeepsOriginalTeamEvenWhenNewAccountSelectionIsInvalid() async throws {
    let existing = routingRecord()
    var oldProfile = XcodeSigningTeam(id: "OLDTEAM123", name: "Original account", isFree: true).seedProfile
    oldProfile.signingCertificateHashes = ["OLD-CERTIFICATE"]
    let selections: [Result<StoreInstallService.NewInstallSelection, Error>] = [
        .success(.xcode("NEWTEAM456")),
        .success(.independent(accountID: "native@example.test",
            seed: XcodeSigningTeam(id: "NATIVETEA1", name: "Native account", isFree: true).seedProfile)),
        .failure(AutoSignError.command("New account metadata is unavailable"))
    ]
    for selection in selections {
        let profile = try await StoreInstallService.seedProfile(existing: existing, records: [existing], device: routingDevice,
            selection: selection,
            readProfile: { url in
                #expect(url.path == existing.profilePath)
                return oldProfile
            }, xcodeTeams: {
                Issue.record("An update must not resolve the new-install Xcode selection")
                return []
            }, bestInstalledProfile: { _ in
                Issue.record("An update must not use another cached profile")
                return nil
            })
        #expect(profile.teamIdentifier == existing.teamIdentifier)
        #expect(profile.signingCertificateHashes == ["OLD-CERTIFICATE"])
    }
}

@Test @MainActor func newXcodeInstallationUsesSnapshottedTeamWithoutAnExistingProfile() async throws {
    let suite = "AutoSignTests.InstallAccountSnapshot.\(UUID().uuidString)"
    let preferences = try #require(UserDefaults(suiteName: suite))
    defer { preferences.removePersistentDomain(forName: suite) }
    let old = XcodeSigningTeam(id: "OLDTEAM123", name: "Old account", isFree: true)
    let new = XcodeSigningTeam(id: "NEWTEAM456", name: "New account", isFree: true)
    preferences.set(new.id, forKey: XcodeSigningTeams.selectedTeamKey)
    preferences.set("/saved/unrelated.mobileprovision", forKey: "profilePath")
    let selection = Result { try StoreInstallService.newInstallSelection(preferences: preferences) }
    // Preferences can change during a download, but the current task already chose its team.
    preferences.set(old.id, forKey: XcodeSigningTeams.selectedTeamKey)
    let profile = try await StoreInstallService.seedProfile(existing: nil,
        records: [routingRecord(), routingRecord(device: "phone")], device: routingDevice, selection: selection,
        readProfile: { _ in
            Issue.record("An explicitly selected Xcode team must not reuse an old team's profile")
            return old.seedProfile
        }, xcodeTeams: { [old, new] }, bestInstalledProfile: { _ in
            Issue.record("A new Xcode team does not require a cached provisioning profile")
            return nil
        })
    #expect(profile.teamIdentifier == new.id)
    #expect(profile.applicationIdentifier == new.id + ".*")
    #expect(profile.signingCertificateHashes.isEmpty)
}

@Test @MainActor func unavailableExplicitXcodeSelectionFailsWithoutTryingAnotherAccountOrProfile() async {
    let old = XcodeSigningTeam(id: "OLDTEAM123", name: "Old account", isFree: true)
    await #expect(throws: AutoSignError.self) {
        try await StoreInstallService.seedProfile(existing: nil, records: [routingRecord()], device: routingDevice,
            selection: .success(.xcode("NEWTEAM456")), readProfile: { _ in
                Issue.record("Missing selected team must not fall back to an old profile")
                return old.seedProfile
            }, xcodeTeams: { [old] }, bestInstalledProfile: { _ in
                Issue.record("Missing selected team must not search for another account")
                return nil
            })
    }
}

@Test @MainActor func newNativeInstallationKeepsSelectedNativeTeamInsteadOfDeviceHistory() async throws {
    var native = XcodeSigningTeam(id: "NATIVETEA1", name: "Native account", isFree: true).seedProfile
    native.signingCertificateHashes = ["NATIVE-CERTIFICATE"]
    let profile = try await StoreInstallService.seedProfile(existing: nil, records: [routingRecord()], device: routingDevice,
        selection: .success(.independent(accountID: "native@example.test", seed: native)), readProfile: { _ in
            Issue.record("Native selection must not use another team's cached profile")
            return native
        }, xcodeTeams: {
            Issue.record("Native selection must not depend on Xcode accounts")
            return []
        })
    #expect(profile.teamIdentifier == native.teamIdentifier)
    #expect(profile.signingCertificateHashes == native.signingCertificateHashes)
}

@Test @MainActor func legacyProfileFallbackNeverReusesAnotherDevicesTeam() async {
    await #expect(throws: AutoSignError.self) {
        try await StoreInstallService.seedProfile(existing: nil, records: [routingRecord(device: "phone")], device: routingDevice,
            selection: .success(.profile(nil)), readProfile: { _ in
                Issue.record("Another device's saved profile must not become the new-install team")
                return XcodeSigningTeam(id: "OLDTEAM123", name: "Old account", isFree: true).seedProfile
            }, bestInstalledProfile: { device in
                #expect(device.udid == routingDevice.udid)
                return nil
            })
    }
}

@Test func deviceQuotaDiagnosisRecognizesAppleErrorWithoutConfusingOtherLimits() {
    for message in [
        "Your development team has reached the maximum number of registered iPad devices. (5405)",
        "Your development team has reached the maximum number of registered iPhone devices.",
        "Apple request failed (error 5405)"
    ] {
        #expect(SigningQuotaError.isDeviceLimit(message))
    }
    for message in [
        "Request failed (15405)", "Request failed (54050)", "certificate 5405ABC not found",
        "Your development team has reached the maximum number of registered App IDs.",
        "No Accounts: Add a new account in Accounts settings"
    ] {
        #expect(!SigningQuotaError.isDeviceLimit(message))
    }
}

@Test @MainActor func renewalsResolveOriginalTeamsWhileExplicitNewXcodeInstallsHonorTheirSource() throws {
    let suite = "AutoSignTests.SigningAccountRouting.\(UUID().uuidString)"
    let preferences = try #require(UserDefaults(suiteName: suite))
    defer { preferences.removePersistentDomain(forName: suite) }
    func summary(_ email: String, team: String) -> IndependentAccountSummary {
        IndependentAccountSummary(email: email, name: email,
            teams: [.init(id: team, name: team, isFree: true)], authenticatedAt: Date())
    }
    let old = summary("old@example.test", team: "OLDTEAM123")
    let new = summary("new@example.test", team: "NEWTEAM456")
    var configuration = IndependentAccountsConfiguration()
    configuration.upsert(old)
    configuration.upsert(new)
    try IndependentAccountModel.saveConfiguration(configuration, preferences: preferences)

    #expect(try SigningService.provisioningAccount(forTeamID: "OLDTEAM123", preferences: preferences)?.id == old.id)
    #expect(try SigningService.provisioningAccount(forTeamID: "NEWTEAM456", preferences: preferences)?.id == new.id)
    #expect(try SigningService.provisioningAccount(forTeamID: "UNKNOWN123", preferences: preferences) == nil)
    #expect(try SigningService.provisioningAccount(forTeamID: "OLDTEAM123", selection: .xcode,
                                                  preferences: preferences) == nil)

    configuration.selectedAccountID = ""
    try IndependentAccountModel.saveConfiguration(configuration, preferences: preferences)
    #expect(!preferences.bool(forKey: IndependentAccountModel.enabledKey))
    // Choosing Xcode for new apps does not turn off saved native accounts for old apps.
    #expect(try SigningService.provisioningAccount(forTeamID: "OLDTEAM123", preferences: preferences)?.id == old.id)
    #expect(try SigningService.provisioningAccount(forTeamID: "NEWTEAM456", preferences: preferences)?.id == new.id)
}

@Test @MainActor func unreadableNativeRoutingCannotSilentlyBecomeAnXcodeRenewal() throws {
    let suite = "AutoSignTests.SigningAccountRoutingFailure.\(UUID().uuidString)"
    let preferences = try #require(UserDefaults(suiteName: suite))
    defer { preferences.removePersistentDomain(forName: suite) }
    preferences.set(Data("invalid metadata".utf8), forKey: IndependentAccountModel.configurationKey)
    #expect(throws: IndependentAccountError.self) {
        try SigningService.provisioningAccount(forTeamID: "OLDTEAM123", preferences: preferences)
    }
    #expect(try SigningService.provisioningAccount(forTeamID: "OLDTEAM123", selection: .xcode,
                                                  preferences: preferences) == nil)
}
