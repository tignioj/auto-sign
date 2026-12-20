import AutoSignLocalization
import Foundation
import CryptoKit

struct IPAInstallOptions: Sendable {
    var expectedBundleIdentifier: String?
    var increasedMemoryLimit: Bool?
}

@MainActor
enum StoreInstallService {
    enum NewInstallSelection {
        case independent(accountID: String, seed: ProvisioningProfile)
        case xcode(String)
        case profile(URL?)

        var provisioningAccount: SigningService.AccountSelection {
            switch self {
            case .independent(let accountID, _): .independent(accountID: accountID)
            case .xcode, .profile: .xcode
            }
        }
    }

    static func newInstallSelection(preferences: UserDefaults) throws -> NewInstallSelection {
        let configuration = try IndependentAccountModel.loadConfiguration(preferences: preferences)
        if let owner = configuration.selectedAccount {
            guard let team = configuration.selectedTeam else { throw IndependentAccountError.signInRequired }
            return .independent(accountID: owner.id, seed: IndependentProvisioningService.seedProfile(for: team))
        }
        if let team = preferences.string(forKey: XcodeSigningTeams.selectedTeamKey), !team.isEmpty {
            return .xcode(team)
        }
        return .profile(preferences.string(forKey: "profilePath").map { URL(fileURLWithPath: $0) })
    }

    /// An existing installation always wins over the default for new apps.
    /// Resolve a snapshotted selection, so changing settings during a download
    /// cannot move that installation to a different team.
    static func seedProfile(existing: StoreRecord?, records: [StoreRecord], device: AppleDevice,
                            selection: Result<NewInstallSelection, Error>,
                            readProfile: (URL) async throws -> ProvisioningProfile = { try await SigningService.readProfile(at: $0) },
                            xcodeTeams: () async throws -> [XcodeSigningTeam] = { try await XcodeSigningTeams.discover() },
                            bestInstalledProfile: (AppleDevice) async -> URL? = { await SigningService.bestInstalledProfileURL(for: $0) }) async throws -> ProvisioningProfile {
        if let existing { return try await readProfile(URL(fileURLWithPath: existing.profilePath)) }
        switch try selection.get() {
        case .independent(_, let seed): return seed
        case .xcode(let id):
            guard let team = try await xcodeTeams().first(where: { $0.id == id }) else {
                throw AutoSignError.command(L10n.tr("所选 Xcode 团队 \(id) 已不可用，请在签名设置刷新并重新选择；不会改用其他账号。"))
            }
            return team.seedProfile
        case .profile(let selected):
            let url: URL
            if let selected, FileManager.default.fileExists(atPath: selected.path) { url = selected }
            else if let record = records.first(where: { $0.app.deviceUDID == device.udid }) { url = URL(fileURLWithPath: record.profilePath) }
            else if let installed = await bestInstalledProfile(device) { url = installed }
            else { throw AutoSignError.invalidProfile(L10n.tr("请先在 Mac AutoSign 选择签名账号和团队，或选择描述文件。")) }
            return try await readProfile(url)
        }
    }

    static func install(_ input: StoreInstallRequest, version: SourceAppVersion, preferences: UserDefaults, updating record: StoreRecord? = nil,
                        statusChanged: @escaping @MainActor @Sendable (String, SourceDownloadProgress?) -> Void) async throws -> Date {
        let selection = Result { try newInstallSelection(preferences: preferences) }
        let extensionMode = ExtensionSigningMode.load(from: preferences)
        statusChanged(L10n.tr("正在连接设备…"), nil)
        let device = try await installationDevice(input.deviceUDID, preferences: preferences)
        let directory = try BackgroundRefreshManager.applicationSupportURL().appendingPathComponent("Downloads", isDirectory: true)
        let ipa = try await AppSourceService().download(version, to: directory) { progress in
            if let progress {
                let message = "\(version.displayVersion) · \(progress.description)"
                statusChanged(message, progress)
            } else {
                statusChanged(L10n.tr("正在校验 IPA…"), nil)
            }
        }
        defer { try? FileManager.default.removeItem(at: ipa.deletingLastPathComponent()) }
        let metadata = try await AppSourceService.packageMetadata(at: ipa)
        guard metadata.bundleIdentifier == input.bundleIdentifier else {
            throw AppSourceError.invalid(L10n.tr("下载的 IPA 应用标识与源记录不一致，已停止安装。"))
        }
        try validateRelease(metadata, version: version)
        return try await installPackage(ipa, bundleIdentifier: metadata.bundleIdentifier, device: device,
                                        preferences: preferences, selection: selection, extensionMode: extensionMode,
                                        increasedMemoryLimit: input.increasedMemoryLimit, sourceURL: input.sourceURL,
                                        updating: record) { message in statusChanged(message, nil) }
    }

    static func installUploadedIPA(at ipa: URL, deviceUDID: String, preferences: UserDefaults,
                                   options: IPAInstallOptions = .init(),
                                   statusChanged: @escaping @MainActor @Sendable (String) -> Void) async throws -> Date {
        let selection = Result { try newInstallSelection(preferences: preferences) }
        let extensionMode = ExtensionSigningMode.load(from: preferences)
        try await AppSourceService.validateIPA(at: ipa, expectedSize: nil)
        let metadata = try await AppSourceService.packageMetadata(at: ipa)
        if let expected = options.expectedBundleIdentifier, expected != metadata.bundleIdentifier {
            throw AutoSignError.invalidIPA(L10n.tr("所选 IPA 的应用标识已变化，请重新选择文件。"))
        }
        let device = try await installationDevice(deviceUDID, preferences: preferences)
        return try await installPackage(ipa, bundleIdentifier: metadata.bundleIdentifier, device: device,
                                        preferences: preferences, selection: selection, extensionMode: extensionMode,
                                        increasedMemoryLimit: options.increasedMemoryLimit, statusChanged: statusChanged)
    }

    private static func installationDevice(_ udid: String, preferences: UserDefaults) async throws -> AppleDevice {
        let available = try await DeviceService.connectedDevices(excluding: DeviceRemovalStore.removedUDIDs(from: preferences))
        guard let device = available.first(where: { $0.udid == udid && $0.isReadyForInstallation }) else {
            throw AutoSignError.command(L10n.tr("设备不可用。请解锁设备，检查 Wi-Fi、USB 配对及开发者模式。"))
        }
        return device
    }

    private static func installPackage(_ ipa: URL, bundleIdentifier: String, device: AppleDevice,
                                       preferences: UserDefaults, selection: Result<NewInstallSelection, Error>,
                                       extensionMode: ExtensionSigningMode, increasedMemoryLimit override: Bool?,
                                       sourceURL: String? = nil, updating record: StoreRecord? = nil,
                                       statusChanged: @escaping @MainActor @Sendable (String) -> Void) async throws -> Date {
        let records = try StoreLibrary.records().filter { $0.app.deviceUDID == device.udid }
        let existing: StoreRecord?
        if let record {
            guard record.app.deviceUDID == device.udid,
                  records.contains(where: { $0.app.id == record.app.id && $0.app.bundleIdentifier == record.app.bundleIdentifier }) else {
                throw AutoSignError.command(L10n.tr("原应用记录已变更，请重新同步后再更新。"))
            }
            existing = record
        } else { existing = await existingRecord(sourceID: bundleIdentifier, deviceUDID: device.udid, records: records) }
        let seed = try await seedProfile(existing: existing, records: records, device: device, selection: selection)
        if let team = existing?.teamIdentifier, team != seed.teamIdentifier {
            throw AutoSignError.invalidProfile(L10n.tr("签名团队与原应用不一致，已停止覆盖安装。"))
        }
        let targetID = existing?.app.bundleIdentifier ?? newBundleIdentifier(sourceID: bundleIdentifier, seed: seed)
        let increasedMemoryLimit = override ?? existing?.increasedMemoryLimit ?? (existing != nil && seed.allowsIncreasedMemoryLimit)
        let account = try existing == nil ? selection.get().provisioningAccount : .originalTeam
        let renewedURL = try await SigningService.requestProfile(for: device, bundleIdentifier: targetID, seed: seed,
            selection: account, preferences: preferences, increasedMemoryLimit: increasedMemoryLimit, statusChanged: statusChanged)
        let renewed = try await SigningService.readProfile(at: renewedURL)
        guard renewed.teamIdentifier == seed.teamIdentifier else {
            throw AutoSignError.invalidProfile(L10n.tr("新描述文件的签名团队与原应用不一致，已停止覆盖安装。"))
        }
        let identities = try await SigningService.identities()
        guard let identity = SigningService.identity(for: renewed, available: identities,
                                                    preferredID: existing?.identityID ?? preferences.string(forKey: "identityID")) else {
            throw AutoSignError.invalidProfile(L10n.tr("找不到此签名团队的有效证书，请在 Mac 检查签名账号与本机证书。"))
        }
        let signed = ipa.deletingLastPathComponent().appendingPathComponent("signed-\(UUID().uuidString).ipa")
        defer { try? FileManager.default.removeItem(at: signed) }
        _ = try await SigningService.signAndInstall(ipa: ipa, profileURL: renewedURL, identity: identity,
            device: device, outputIPA: signed, expectedBundleIdentifier: bundleIdentifier,
            installedBundleIdentifier: targetID, sourceURL: sourceURL, extensionMode: extensionMode,
            increasedMemoryLimit: increasedMemoryLimit, accountSelection: account
        ) { _, message in statusChanged(message) }
        return renewed.expirationDate
    }

    static func validateRelease(_ metadata: AppSourceService.PackageMetadata, version: SourceAppVersion) throws {
        guard let actual = metadata.version, StoreUpdateDetector.compareVersions(actual, version.version) == .orderedSame,
              version.buildVersion == nil || metadata.buildVersion == version.buildVersion else {
            throw AppSourceError.invalid(L10n.tr("下载的 IPA 实际版本与源发布版本不一致，已停止安装。请等待源修复后重试。"))
        }
    }
    /// Older manual installs may have a rewritten ID. Their original IPA still identifies the source app.
    static func existingRecord(sourceID: String, deviceUDID: String, records: [StoreRecord],
                               originalID: @Sendable (URL) async -> String? = { try? await AppSourceService.packageBundleIdentifier(at: $0) }) async -> StoreRecord? {
        let owned = records.filter { $0.app.deviceUDID == deviceUDID }
        if let exact = owned.first(where: { $0.sourceBundleIdentifier == sourceID || $0.app.bundleIdentifier == sourceID }) { return exact }
        for record in owned {
            if await originalID(URL(fileURLWithPath: record.ipaPath)) == sourceID { return record }
        }
        return nil
    }

    /// A source's public ID may already belong to its publisher. Each team gets a stable, independent ID.
    static func newBundleIdentifier(sourceID: String, seed: ProvisioningProfile) -> String {
        if SigningService.explicitBundleIdentifier(from: seed.applicationIdentifier) == sourceID { return sourceID }
        let suffix = ".autosign.\(seed.teamIdentifier.lowercased())"
        if sourceID.hasSuffix(suffix) { return sourceID }
        let candidate = sourceID + suffix
        if SigningService.isValidBundleIdentifier(candidate) { return candidate }
        let digest = SHA256.hash(data: Data(sourceID.utf8)).map { String(format: "%02x", $0) }.joined()
        return "com.autosign.\(seed.teamIdentifier.lowercased()).app\(digest.prefix(24))"
    }
}
