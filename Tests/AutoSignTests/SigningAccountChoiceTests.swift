import Foundation
import Testing
@testable import AutoSign

@Test func concreteSigningChoicesShowAccountsWithoutDuplicatingTheirXcodeTeams() {
    let accounts = [choiceAccount("first@example.test", teams: ["AAAAAAAAAA"]),
                    choiceAccount("second@example.test", teams: ["BBBBBBBBBB", "CCCCCCCCCC"])]
    let teams = [choiceTeam("AAAAAAAAAA"), choiceTeam("DDDDDDDDDD")]
    let choices = SigningAccountChoice.choices(accounts: accounts, xcodeTeams: teams,
        selectedAccountID: "second@example.test", selectedTeamID: "CCCCCCCCCC", selectedXcodeTeamID: "AAAAAAAAAA")

    #expect(choices.count == 4)
    #expect(choices.filter(\.isSelected).map(\.route) == [.independent(accountID: "second@example.test", teamID: "CCCCCCCCCC")])
    #expect(!choices.contains { $0.route == .xcode(teamID: "AAAAAAAAAA") })
    #expect(choices.contains { $0.route == .xcode(teamID: "DDDDDDDDDD") })
    #expect(choices.first?.title == "first@example.test")
    #expect(Set(choices.map(\.id)).count == choices.count)
}

@Test func currentXcodeRouteRemainsVisibleWhenItsNativeAccountIsAlsoSaved() {
    let account = choiceAccount("first@example.test", teams: ["AAAAAAAAAA"])
    let choices = SigningAccountChoice.choices(accounts: [account], xcodeTeams: [choiceTeam("AAAAAAAAAA")],
        selectedAccountID: "", selectedTeamID: "", selectedXcodeTeamID: "AAAAAAAAAA")

    #expect(choices.count == 2)
    #expect(choices.filter(\.isSelected).map(\.route) == [.xcode(teamID: "AAAAAAAAAA")])
    #expect(choices.first { $0.route == .independent(accountID: account.id, teamID: "AAAAAAAAAA") }?.isSelected == false)

    let advanced = SigningAccountChoice.choices(accounts: [account], xcodeTeams: [choiceTeam("AAAAAAAAAA")],
        selectedAccountID: account.id, selectedTeamID: "AAAAAAAAAA", selectedXcodeTeamID: "", includeAlternativeXcode: true)
    #expect(advanced.count == 2)
    #expect(advanced.filter(\.isSelected).map(\.route) == [.independent(accountID: account.id, teamID: "AAAAAAAAAA")])
}

@Test func unreadableSelectedXcodeTeamRemainsSelectedAndCannotBeMistakenForAnAvailableTeam() {
    let choices = SigningAccountChoice.choices(accounts: [], xcodeTeams: [choiceTeam("BBBBBBBBBB")],
        selectedAccountID: "", selectedTeamID: "", selectedXcodeTeamID: "AAAAAAAAAA",
        aliases: ["AAAAAAAAAA": "Work account"])
    let selected = choices.first(where: \.isSelected)
    #expect(selected?.route == .xcode(teamID: "AAAAAAAAAA"))
    #expect(selected?.title == "Work account")
    #expect(selected?.isAvailable == false)
    #expect(selected?.isFree == nil)
    #expect(choices.filter(\.isSelected).count == 1)
}

@Test func signingNicknamesDoNotBecomeAccountEmailsOrChangeSigningRoutes() {
    let choices = SigningAccountChoice.choices(accounts: [], xcodeTeams: [choiceTeam("AAAAAAAAAA")],
        selectedAccountID: "", selectedTeamID: "", selectedXcodeTeamID: "AAAAAAAAAA",
        aliases: ["AAAAAAAAAA": "  personal@example.test\n  "])
    #expect(choices.first?.title == "personal@example.test")
    #expect(choices.first?.userLabel == "personal@example.test")
    #expect(choices.first?.route == .xcode(teamID: "AAAAAAAAAA"))
    #expect(choices.first?.teamName == "Team AAAAAAAAAA")
    #expect(SigningAccountChoice.normalizedAlias(" \n\t ") == nil)
    #expect(SigningAccountChoice.normalizedAlias(String(repeating: "名", count: 121))?.count == 120)
}

@MainActor @Test func signingNicknamesPersistSeparatelyFromTeamSelectionAndCanBeCleared() {
    let suite = "AutoSignTests.SigningChoice." + UUID().uuidString
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    preferences.set("BBBBBBBBBB", forKey: XcodeSigningTeams.selectedTeamKey)
    let model = AppModel(performInitialRefresh: false, preferences: preferences)
    model.setXcodeTeamAlias("  My iPad account  ", for: "AAAAAAAAAA")
    #expect(model.displayName(for: choiceTeam("AAAAAAAAAA")) == "My iPad account")
    #expect(preferences.string(forKey: XcodeSigningTeams.selectedTeamKey) == "BBBBBBBBBB")
    let restored = AppModel(performInitialRefresh: false, preferences: preferences)
    #expect(restored.xcodeTeamAliases["AAAAAAAAAA"] == "My iPad account")
    restored.setXcodeTeamAlias("", for: "AAAAAAAAAA")
    #expect(restored.displayName(for: choiceTeam("AAAAAAAAAA")) == "Team AAAAAAAAAA")
    #expect(restored.xcodeTeamAliases["AAAAAAAAAA"] == nil)
    restored.setXcodeTeamAlias("Invalid team", for: "invalid")
    #expect(restored.xcodeTeamAliases["invalid"] == nil)
}

private func choiceAccount(_ email: String, teams: [String]) -> IndependentAccountSummary {
    IndependentAccountSummary(email: email, name: "Fixture", teams: teams.map {
        IndependentTeam(id: $0, name: "Team " + $0, isFree: true)
    }, authenticatedAt: Date(timeIntervalSince1970: 1_700_000_000))
}

private func choiceTeam(_ id: String) -> XcodeSigningTeam {
    XcodeSigningTeam(id: id, name: "Team " + id, isFree: true)
}
