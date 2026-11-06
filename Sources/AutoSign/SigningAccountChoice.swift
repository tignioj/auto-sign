import Foundation

/// A concrete signing identity shown as one selectable row. A display nickname
/// never participates in account lookup, signing, or team selection.
struct SigningAccountChoice: Identifiable, Equatable, Sendable {
    enum Route: Equatable, Sendable {
        case independent(accountID: String, teamID: String)
        case xcode(teamID: String)

        var id: String {
            switch self {
            case .independent(let accountID, let teamID): "independent:\(accountID):\(teamID)"
            case .xcode(let teamID): "xcode:\(teamID)"
            }
        }

        var teamID: String {
            switch self {
            case .independent(_, let teamID), .xcode(let teamID): teamID
            }
        }
    }

    let route: Route
    let title: String
    let teamName: String
    let isFree: Bool?
    let isSelected: Bool
    let isAvailable: Bool
    let userLabel: String?

    var id: String { route.id }
    var teamID: String { route.teamID }

    static func choices(accounts: [IndependentAccountSummary], xcodeTeams: [XcodeSigningTeam],
                        selectedAccountID: String, selectedTeamID: String, selectedXcodeTeamID: String,
                        aliases: [String: String] = [:], includeAlternativeXcode: Bool = false) -> [Self] {
        let nativeTeamIDs = Set(accounts.flatMap { $0.teams.map(\.id) })
        var choices = accounts.flatMap { account in
            account.teams.map { team in
                Self(route: .independent(accountID: account.id, teamID: team.id),
                     title: account.email, teamName: team.name, isFree: team.isFree,
                     isSelected: selectedAccountID == account.id && selectedTeamID == team.id,
                     isAvailable: true, userLabel: nil)
            }
        }
        choices += xcodeTeams.compactMap { team in
            let isSelected = selectedAccountID.isEmpty && selectedXcodeTeamID == team.id
            guard includeAlternativeXcode || isSelected || !nativeTeamIDs.contains(team.id) else { return nil }
            let nickname = normalizedAlias(aliases[team.id] ?? "")
            return Self(route: .xcode(teamID: team.id), title: nickname ?? team.name,
                        teamName: team.name, isFree: team.isFree, isSelected: isSelected,
                        isAvailable: true, userLabel: nickname)
        }
        // A removed or temporarily unreadable team stays visible as unavailable.
        // Discovery must never replace the user's explicit selection.
        if selectedAccountID.isEmpty, !selectedXcodeTeamID.isEmpty,
           !xcodeTeams.contains(where: { $0.id == selectedXcodeTeamID }) {
            let nickname = normalizedAlias(aliases[selectedXcodeTeamID] ?? "")
            choices.append(Self(route: .xcode(teamID: selectedXcodeTeamID),
                                title: nickname ?? selectedXcodeTeamID, teamName: selectedXcodeTeamID,
                                isFree: nil, isSelected: true, isAvailable: false, userLabel: nickname))
        }
        return choices
    }

    static func normalizedAlias(_ input: String) -> String? {
        let value = input.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : String(value.prefix(120))
    }
}
