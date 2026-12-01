import Foundation
import Testing
@testable import AutoSign

@MainActor @Test func singletonAccountMetadataMigratesWithoutReadingCredentials() throws {
    let preferences = multiAccountPreferences()
    defer { preferences.removePersistentDomain(forName: preferencesSuite(preferences)) }
    let original = accountSummary(" First@Example.Test ", teams: ["TEAM-A", "TEAM-B"])
    preferences.set(try JSONEncoder().encode(original), forKey: IndependentAccountModel.summaryKey)
    preferences.set("TEAM-B", forKey: IndependentAccountModel.teamKey)
    preferences.set(true, forKey: IndependentAccountModel.enabledKey)

    let model = IndependentAccountModel(preferences: preferences)
    #expect(model.accounts.count == 1)
    #expect(model.summary?.email == "first@example.test")
    #expect(model.selectedAccountID == "first@example.test")
    #expect(model.selectedTeamID == "TEAM-B")
    #expect(preferences.data(forKey: IndependentAccountModel.configurationKey) != nil)
    #expect(try IndependentAccountModel.selectedTeam(preferences: preferences)?.id == "TEAM-B")
}

@MainActor @Test func multipleAccountsRetainTheirOwnTeamsWhenSwitchingNewInstallDefault() throws {
    let preferences = multiAccountPreferences()
    defer { preferences.removePersistentDomain(forName: preferencesSuite(preferences)) }
    var configuration = IndependentAccountsConfiguration()
    configuration.upsert(accountSummary("first@example.test", teams: ["TEAM-A", "TEAM-B"]))
    configuration.selectedTeamIDs["first@example.test"] = "TEAM-B"
    configuration.upsert(accountSummary("second@example.test", teams: ["TEAM-C"]))
    try IndependentAccountModel.saveConfiguration(configuration, preferences: preferences)
    let model = IndependentAccountModel(preferences: preferences)

    func checkSelection(account: String, team: String) throws {
        guard case let .independent(accountID, seed) = try StoreInstallService.newInstallSelection(preferences: preferences) else {
            Issue.record("Expected an independent account")
            return
        }
        #expect(accountID == account)
        #expect(seed.teamIdentifier == team)
    }
    #expect(model.summary?.email == "second@example.test")
    try checkSelection(account: "second@example.test", team: "TEAM-C")
    model.selectAccount("FIRST@EXAMPLE.TEST")
    #expect(model.selectedTeamID == "TEAM-B")
    try checkSelection(account: "first@example.test", team: "TEAM-B")
    model.useXcode()
    #expect(model.summary == nil)
    #expect(model.accounts.count == 2)
    #expect(!preferences.bool(forKey: IndependentAccountModel.enabledKey))
    #expect(try IndependentAccountModel.account(forTeamID: "TEAM-A", preferences: preferences)?.email == "first@example.test")
    #expect(try IndependentAccountModel.account(forTeamID: "TEAM-C", preferences: preferences)?.email == "second@example.test")
    #expect(try IndependentAccountModel.account(forTeamID: "UNKNOWN", preferences: preferences) == nil)
    #expect(try IndependentAccountModel.selectedTeam(preferences: preferences) == nil)

    let reloaded = IndependentAccountModel(preferences: preferences)
    #expect(reloaded.summary == nil)
    reloaded.selectAccount("first@example.test")
    #expect(reloaded.selectedTeamID == "TEAM-B")
}

@Test func nativeAccountUpsertAndRemovalPreserveOtherAccountsAndTeamSelections() throws {
    var configuration = IndependentAccountsConfiguration()
    configuration.upsert(accountSummary("first@example.test", teams: ["TEAM-A", "TEAM-B"]))
    configuration.selectedTeamIDs["first@example.test"] = "TEAM-B"
    configuration.upsert(accountSummary("second@example.test", teams: ["TEAM-C"]))
    configuration.upsert(accountSummary(" FIRST@example.test ", teams: ["TEAM-A", "TEAM-B"]))
    #expect(configuration.accounts.count == 2)
    #expect(configuration.selectedAccountID == "first@example.test")
    #expect(configuration.selectedTeam?.id == "TEAM-B")
    configuration.remove("first@example.test")
    #expect(configuration.accounts.map(\.id) == ["second@example.test"])
    #expect(configuration.selectedAccountID.isEmpty)
    #expect(configuration.selectedTeamIDs["first@example.test"] == nil)
    #expect(configuration.selectedTeamIDs["second@example.test"] == "TEAM-C")
    _ = try configuration.validated()
}

@Test func accountsSharingATeamHaveDeterministicRoutingWithoutTryingAnotherAccount() {
    var configuration = IndependentAccountsConfiguration()
    configuration.upsert(accountSummary("first@example.test", teams: ["SHARED"]))
    configuration.upsert(accountSummary("second@example.test", teams: ["SHARED"]))
    #expect(configuration.account(forTeamID: "SHARED")?.email == "second@example.test")
    configuration.selectedAccountID = ""
    #expect(configuration.account(forTeamID: "SHARED")?.email == "first@example.test")
}

@Test @MainActor func inFlightInstallKeepsItsAccountWhenASecondAccountSharesTheTeam() throws {
    let preferences = multiAccountPreferences()
    defer { preferences.removePersistentDomain(forName: preferencesSuite(preferences)) }
    let team = "SHARED1234"
    let first = accountSummary("first@example.test", teams: [team])
    let second = accountSummary("second@example.test", teams: [team])
    var configuration = IndependentAccountsConfiguration()
    configuration.upsert(first)
    try IndependentAccountModel.saveConfiguration(configuration, preferences: preferences)
    let selection = try StoreInstallService.newInstallSelection(preferences: preferences).provisioningAccount

    configuration.upsert(second)
    try IndependentAccountModel.saveConfiguration(configuration, preferences: preferences)
    var requested: [String] = []
    let credentials = try SigningService.provisioningCredentials(forTeamID: team, selection: selection, preferences: preferences) { email in
        requested.append(email)
        return accountCredentials(email)
    }
    #expect(requested == [first.id])
    #expect(credentials?.email == first.email)
    #expect(try SigningService.provisioningAccount(forTeamID: team, preferences: preferences)?.id == second.id)
    #expect(try SigningService.provisioningAccount(forTeamID: team, selection: .xcode, preferences: preferences) == nil)

    requested.removeAll()
    #expect(throws: IndependentAccountError.self) {
        try SigningService.provisioningCredentials(forTeamID: team, selection: selection, preferences: preferences) { email in
            requested.append(email)
            return nil
        }
    }
    #expect(requested == [first.id])

    // Neither changed membership nor sign-out can redirect an accepted task to the other account.
    configuration.upsert(accountSummary(first.email, teams: ["OTHER12345"]), selectForNewInstall: false)
    try IndependentAccountModel.saveConfiguration(configuration, preferences: preferences)
    func expectUnavailable() {
        #expect(throws: IndependentAccountError.self) {
            try SigningService.provisioningCredentials(forTeamID: team, selection: selection, preferences: preferences) { _ in
                Issue.record("An unavailable signing account must fail before reading a credential")
                return nil
            }
        }
    }
    expectUnavailable()
    configuration.remove(first.id)
    try IndependentAccountModel.saveConfiguration(configuration, preferences: preferences)
    expectUnavailable()
}

@Test func managingSavedAccountsDoesNotChangeTheNewInstallationChoice() throws {
    var configuration = IndependentAccountsConfiguration()
    configuration.upsert(accountSummary("first@example.test", teams: ["TEAM-A"]))
    configuration.upsert(accountSummary("second@example.test", teams: ["TEAM-B"]), selectForNewInstall: false)
    #expect(configuration.selectedAccountID == "first@example.test")
    configuration.upsert(accountSummary("second@example.test", teams: ["TEAM-C"]), selectForNewInstall: false)
    #expect(configuration.selectedAccountID == "first@example.test")
    #expect(configuration.selectedTeamIDs["second@example.test"] == "TEAM-C")
    configuration.remove("second@example.test")
    #expect(configuration.selectedAccountID == "first@example.test")
    configuration.selectedAccountID = ""
    configuration.upsert(accountSummary("third@example.test", teams: ["TEAM-D"]), selectForNewInstall: false)
    #expect(configuration.selectedAccount == nil)
    #expect(configuration.accounts.count == 2)
    _ = try configuration.validated()
}

@MainActor @Test func corruptAccountMetadataIsPreservedAndCannotFallBackToXcode() throws {
    let preferences = multiAccountPreferences()
    defer { preferences.removePersistentDomain(forName: preferencesSuite(preferences)) }
    let corrupt = Data("corrupt account snapshot".utf8)
    preferences.set(corrupt, forKey: IndependentAccountModel.configurationKey)
    preferences.set(try JSONEncoder().encode(accountSummary("legacy@example.test", teams: ["LEGACY"])),
                    forKey: IndependentAccountModel.summaryKey)
    preferences.set(false, forKey: IndependentAccountModel.enabledKey)
    let model = IndependentAccountModel(preferences: preferences)
    model.useXcode()
    model.signOut()
    #expect(preferences.data(forKey: IndependentAccountModel.configurationKey) == corrupt)
    #expect(throws: IndependentAccountError.self) {
        try IndependentAccountModel.account(forTeamID: "LEGACY", preferences: preferences)
    }
    #expect(throws: IndependentAccountError.self) {
        try IndependentAccountModel.selectedAccount(preferences: preferences)
    }
}

@Test func invalidSelectedTeamCannotSilentlyChooseAnotherTeam() {
    var configuration = IndependentAccountsConfiguration()
    configuration.upsert(accountSummary("first@example.test", teams: ["TEAM-A"]))
    configuration.selectedTeamIDs["first@example.test"] = "REMOVED-TEAM"
    #expect(throws: IndependentAccountError.self) { try configuration.validated() }
}

@MainActor @Test func missingLegacyAccountMetadataCannotChangeAnEnabledNativeDefaultToXcode() {
    let preferences = multiAccountPreferences()
    defer { preferences.removePersistentDomain(forName: preferencesSuite(preferences)) }
    preferences.set(true, forKey: IndependentAccountModel.enabledKey)
    #expect(throws: IndependentAccountError.self) { try IndependentAccountModel.loadConfiguration(preferences: preferences) }
    #expect(preferences.object(forKey: IndependentAccountModel.configurationKey) == nil)
}

@MainActor @Test func legacyCredentialsAreOnlyAvailableToTheirOwnNormalizedAccount() throws {
    let legacy = try JSONEncoder().encode(accountCredentials(" First@Example.Test "))
    var reads: [String] = []
    let loaded = try AppleAccountStore.loadCredentials(email: "first@example.test") { key in
        reads.append(key)
        return key == AppleAccountStore.account ? legacy : nil
    }
    #expect(loaded?.authToken == "first-token")
    #expect(reads == [AppleAccountStore.credentialAccount(for: "first@example.test"), AppleAccountStore.account])
    #expect(try AppleAccountStore.loadCredentials(email: "second@example.test") { key in
        key == AppleAccountStore.account ? legacy : nil
    } == nil)
    #expect(AppleAccountStore.credentialAccount(for: " First@Example.Test ") == AppleAccountStore.credentialAccount(for: "first@example.test"))
    #expect(AppleAccountStore.credentialAccount(for: "first@example.test") != AppleAccountStore.credentialAccount(for: "second@example.test"))
}

@MainActor @Test func credentialReadFailureOrMismatchedV2EntryNeverFallsBackToLegacy() throws {
    let legacy = try JSONEncoder().encode(accountCredentials("first@example.test"))
    var reads: [String] = []
    #expect(throws: CredentialFixtureError.self) {
        try AppleAccountStore.loadCredentials(email: "first@example.test") { key in
            reads.append(key)
            if key == AppleAccountStore.account { return legacy }
            throw CredentialFixtureError.readDenied
        }
    }
    #expect(reads == [AppleAccountStore.credentialAccount(for: "first@example.test")])
    let wrong = try JSONEncoder().encode(accountCredentials("second@example.test"))
    #expect(throws: IndependentAccountError.self) {
        try AppleAccountStore.loadCredentials(email: "first@example.test") { key in
            key == AppleAccountStore.account ? legacy : wrong
        }
    }
}

@MainActor @Test func removingOneCredentialPreservesOtherAccountsAndPreventsLegacyResurrection() throws {
    let firstKey = AppleAccountStore.credentialAccount(for: "first@example.test")
    let secondKey = AppleAccountStore.credentialAccount(for: "second@example.test")
    let first = try JSONEncoder().encode(accountCredentials("first@example.test"))
    let second = try JSONEncoder().encode(accountCredentials("second@example.test"))
    var items = [firstKey: first, secondKey: second, AppleAccountStore.account: first]
    try AppleAccountStore.removeCredentials(email: "second@example.test", read: { items[$0] }, remove: { items.removeValue(forKey: $0) })
    #expect(items[firstKey] == first)
    #expect(items[AppleAccountStore.account] == first)
    #expect(items[secondKey] == nil)
    items[secondKey] = second
    try AppleAccountStore.removeCredentials(email: " FIRST@EXAMPLE.TEST ", read: { items[$0] }, remove: { items.removeValue(forKey: $0) })
    #expect(items[firstKey] == nil)
    #expect(items[AppleAccountStore.account] == nil)
    #expect(items[secondKey] == second)
    #expect(try AppleAccountStore.loadCredentials(email: "first@example.test", read: { items[$0] }) == nil)
}

private enum CredentialFixtureError: Error { case readDenied }

@MainActor @Test func failedLegacyLogoutKeepsTheLatestAccountSession() throws {
    let key = AppleAccountStore.credentialAccount(for: "first@example.test")
    let legacy = try JSONEncoder().encode(accountCredentials("first@example.test"))
    var removed: [String] = []
    #expect(throws: CredentialFixtureError.self) {
        try AppleAccountStore.removeCredentials(email: "first@example.test", read: { _ in legacy }, remove: { item in
            if item == AppleAccountStore.account { throw CredentialFixtureError.readDenied }
            removed.append(item)
        })
    }
    #expect(!removed.contains(key))
}

private func accountSummary(_ email: String, teams: [String]) -> IndependentAccountSummary {
    IndependentAccountSummary(email: email, name: "Fixture", teams: teams.map {
        IndependentTeam(id: $0, name: $0, isFree: true)
    }, authenticatedAt: Date(timeIntervalSince1970: 1_700_000_000))
}

private func accountCredentials(_ email: String) -> AppleAccountCredentials {
    AppleAccountCredentials(email: email, password: "fixture-password", dsid: "fixture-dsid", authToken: "first-token",
                            firstName: "Fixture", lastName: "User", authenticatedAt: Date(timeIntervalSince1970: 1_700_000_000))
}

private func multiAccountPreferences() -> UserDefaults {
    let suite = "AutoSignTests.MultiAccount." + UUID().uuidString
    let preferences = UserDefaults(suiteName: suite)!
    preferences.set(suite, forKey: "testSuiteName")
    return preferences
}

private func preferencesSuite(_ preferences: UserDefaults) -> String {
    preferences.string(forKey: "testSuiteName")!
}
