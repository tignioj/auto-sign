import AutoSignLocalization
import Foundation

struct XcodeSigningTeam: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let isFree: Bool

    var seedProfile: ProvisioningProfile {
        ProvisioningProfile(name: name, uuid: "xcode-seed", expirationDate: .distantPast,
            applicationIdentifier: id + ".*", teamIdentifier: id, provisionedDevices: [],
            provisionsAllDevices: false, entitlements: [:], timeToLiveDays: isFree ? 7 : nil)
    }
}

/// Read only Xcode's public account/team index, never its tokens or passwords.
/// Xcode chooses an authenticated account for DEVELOPMENT_TEAM during signing.
enum XcodeSigningTeams {
    static let selectedTeamKey = "newInstallXcodeTeamID"

    static func discover() async throws -> [XcodeSigningTeam] {
        let result = try await ProcessRunner.checked("/usr/bin/defaults", ["export", "com.apple.dt.Xcode", "-"],
            context: L10n.tr("无法读取 Xcode 团队，请在 Xcode 登录后刷新账号与证书。"))
        return try parse(result.data)
    }

    static func parse(_ data: Data) throws -> [XcodeSigningTeam] {
        guard let root = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let lists = root["DVTDeveloperAccountManagerAppleIDLists"] as? [String: Any],
              let accounts = lists["IDE.Identifiers.Prod"] as? [Any] else {
            throw AutoSignError.command(L10n.tr("无法读取 Xcode 团队，请在 Xcode 登录后刷新账号与证书。"))
        }
        let byAccount = root["IDEProvisioningTeamByIdentifier"] as? [String: Any] ?? [:]
        let identifiers = accounts.compactMap { entry -> String? in
            if let value = entry as? String { return value }
            return (entry as? [String: Any])?["identifier"] as? String
        }
        var teams: [String: XcodeSigningTeam] = [:]
        // Ignore stale teams belonging only to an account removed from Xcode.
        for identifier in identifiers.sorted() {
            for team in byAccount[identifier] as? [[String: Any]] ?? [] {
                guard let id = team["teamID"] as? String, isValidTeamID(id) else { continue }
                let name = (team["teamName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id
                teams[id] = XcodeSigningTeam(id: id, name: name,
                    isFree: team["isFreeProvisioningTeam"] as? Bool ?? (team["teamType"] as? String == "Personal Team"))
            }
        }
        return teams.values.sorted { $0.id < $1.id }
    }

    static func isValidTeamID(_ id: String) -> Bool {
        id.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil
    }

    static func selectedTeam(in teams: [XcodeSigningTeam], preferences: UserDefaults = .standard) throws -> XcodeSigningTeam? {
        guard let id = preferences.string(forKey: selectedTeamKey), !id.isEmpty else { return nil }
        guard let team = teams.first(where: { $0.id == id }) else {
            throw AutoSignError.command(L10n.tr("所选 Xcode 团队 \(id) 已不可用，请在签名设置刷新并重新选择；不会改用其他账号。"))
        }
        return team
    }
}
