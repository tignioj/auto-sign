import AutoSignLocalization
import Foundation
@preconcurrency import AltSign

/// Public account metadata only. Passwords and sessions live in separate keychain items.
struct IndependentAccountsConfiguration: Codable, Sendable {
    var accounts: [IndependentAccountSummary] = []
    var selectedAccountID = "" // Empty selects Xcode for new installations.
    var selectedTeamIDs: [String: String] = [:]

    var selectedAccount: IndependentAccountSummary? { accounts.first { $0.id == selectedAccountID } }
    var selectedTeam: IndependentTeam? {
        guard let account = selectedAccount else { return nil }
        return account.teams.first { $0.id == selectedTeamIDs[account.id] } ?? account.teams.first
    }

    func account(forTeamID teamID: String) -> IndependentAccountSummary? {
        if let selectedAccount, selectedAccount.teams.contains(where: { $0.id == teamID }) { return selectedAccount }
        return accounts.first { $0.teams.contains { $0.id == teamID } }
    }

    mutating func upsert(_ value: IndependentAccountSummary, selectForNewInstall: Bool = true) {
        var value = value
        value.email = AppleAccountStore.normalizedEmail(value.email)
        if let index = accounts.firstIndex(where: { $0.id == value.id }) { accounts[index] = value }
        else { accounts.append(value) }
        if selectForNewInstall { selectedAccountID = value.id }
        if !value.teams.contains(where: { $0.id == selectedTeamIDs[value.id] }) {
            selectedTeamIDs[value.id] = value.teams.first?.id
        }
    }

    mutating func remove(_ id: String) {
        accounts.removeAll { $0.id == id }
        selectedTeamIDs.removeValue(forKey: id)
        if selectedAccountID == id { selectedAccountID = "" }
    }

    func validated() throws -> Self {
        let ids = accounts.map(\.id)
        guard ids.allSatisfy({ !$0.isEmpty }), Set(ids).count == ids.count,
              selectedAccountID.isEmpty || ids.contains(selectedAccountID),
              accounts.allSatisfy({ account in
                  !account.teams.isEmpty && account.teams.allSatisfy { !$0.id.isEmpty }
                      && Set(account.teams.map(\.id)).count == account.teams.count
                      && (selectedTeamIDs[account.id] == nil || account.teams.contains { $0.id == selectedTeamIDs[account.id] })
              }) else {
            throw IndependentAccountError.invalidConfiguration
        }
        return self
    }
}

@MainActor
final class IndependentAccountModel: ObservableObject {
    static let shared = IndependentAccountModel()
    nonisolated static let enabledKey = "independentAppleAccountEnabled"
    static let summaryKey = "independentAppleAccountSummary"
    static let teamKey = "independentAppleTeamID"
    static let configurationKey = "independentAppleAccountsV2"

    @Published private(set) var accounts: [IndependentAccountSummary] = []
    @Published private(set) var selectedAccountID = ""
    var summary: IndependentAccountSummary? { accounts.first { $0.id == selectedAccountID } }
    @Published private(set) var isBusy = false
    @Published private(set) var needsVerification = false
    @Published private(set) var status = L10n.tr("在 AutoSign 登录 Apple 账号，可独立签发并在锁屏时续签。")
    @Published var selectedTeamID = "" {
        didSet {
            guard !isRestoringSelection, selectedTeamID != oldValue, let summary,
                  summary.teams.contains(where: { $0.id == selectedTeamID }) else { return }
            do {
                var configuration = try Self.loadConfiguration(preferences: preferences)
                configuration.selectedTeamIDs[summary.id] = selectedTeamID
                try Self.saveConfiguration(configuration, preferences: preferences)
            } catch { status = error.localizedDescription }
        }
    }
    private let preferences: UserDefaults
    private var isRestoringSelection = false
    private var configurationLoadFailed = false
    private var verificationReply: ((String?) -> Void)?
    private var verificationTimeout: Task<Void, Never>?
    private var verificationSubmitted = false

    nonisolated static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        do {
            let configuration = try Self.loadConfiguration(preferences: preferences)
            // Persist a single metadata snapshot before updating compatibility keys.
            try Self.saveConfiguration(configuration, preferences: preferences)
            apply(configuration)
            if summary != nil { status = L10n.tr("独立续签已启用；登录凭据保存在此 Mac 的系统钥匙串。") }
        } catch {
            configurationLoadFailed = true
            status = error.localizedDescription
        }
    }

    static func loadConfiguration(preferences: UserDefaults = .standard) throws -> IndependentAccountsConfiguration {
        do {
            if let stored = preferences.object(forKey: configurationKey) {
                guard let data = stored as? Data else { throw IndependentAccountError.invalidConfiguration }
                return try JSONDecoder().decode(IndependentAccountsConfiguration.self, from: data).validated()
            }
            var configuration = IndependentAccountsConfiguration()
            if let stored = preferences.object(forKey: summaryKey) {
                guard let data = stored as? Data else { throw IndependentAccountError.invalidConfiguration }
                let summary = try JSONDecoder().decode(IndependentAccountSummary.self, from: data)
                configuration.upsert(summary)
                if let team = preferences.string(forKey: teamKey), summary.teams.contains(where: { $0.id == team }) {
                    configuration.selectedTeamIDs[summary.id] = team
                }
                if !preferences.bool(forKey: enabledKey) { configuration.selectedAccountID = "" }
            } else if preferences.bool(forKey: enabledKey) {
                throw IndependentAccountError.invalidConfiguration
            }
            return try configuration.validated()
        } catch {
            throw IndependentAccountError.invalidConfiguration
        }
    }

    static func saveConfiguration(_ configuration: IndependentAccountsConfiguration, preferences: UserDefaults = .standard) throws {
        let configuration = try configuration.validated()
        let data = try JSONEncoder().encode(configuration)
        let selectedData = try configuration.selectedAccount.map { try JSONEncoder().encode($0) }
        preferences.set(data, forKey: configurationKey)
        preferences.set(selectedData, forKey: summaryKey)
        preferences.set(configuration.selectedTeam?.id, forKey: teamKey)
        preferences.set(configuration.selectedAccount != nil, forKey: enabledKey)
    }

    static func savedAccounts(preferences: UserDefaults = .standard) throws -> [IndependentAccountSummary] {
        try loadConfiguration(preferences: preferences).accounts
    }

    static func selectedAccount(preferences: UserDefaults = .standard) throws -> IndependentAccountSummary? {
        try loadConfiguration(preferences: preferences).selectedAccount
    }

    static func selectedTeam(preferences: UserDefaults = .standard) throws -> IndependentTeam? {
        try loadConfiguration(preferences: preferences).selectedTeam
    }

    static func account(forTeamID teamID: String, preferences: UserDefaults = .standard) throws -> IndependentAccountSummary? {
        try loadConfiguration(preferences: preferences).account(forTeamID: teamID)
    }

    private func apply(_ configuration: IndependentAccountsConfiguration) {
        isRestoringSelection = true
        accounts = configuration.accounts
        selectedAccountID = configuration.selectedAccountID
        selectedTeamID = configuration.selectedTeam?.id ?? ""
        isRestoringSelection = false
    }

    func selectAccount(_ id: String) {
        guard !isBusy, !configurationLoadFailed else { return }
        do {
            var configuration = try Self.loadConfiguration(preferences: preferences)
            let id = AppleAccountStore.normalizedEmail(id)
            guard id.isEmpty || configuration.accounts.contains(where: { $0.id == id }) else { return }
            configuration.selectedAccountID = id
            try Self.saveConfiguration(configuration, preferences: preferences)
            apply(configuration)
            status = id.isEmpty ? L10n.tr("新安装使用 Xcode 所选团队；已有应用继续使用原团队的账号续签。")
                : L10n.tr("已切换新安装使用的独立账号；已有应用继续使用原团队的账号续签。")
        } catch { status = error.localizedDescription }
    }

    func useXcode() { selectAccount("") }

    @discardableResult
    func signIn(email: String, password: String, selectForNewInstall: Bool = true) async -> Bool {
        guard !isBusy, !configurationLoadFailed else { return false }
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !email.isEmpty, !password.isEmpty else { status = L10n.tr("请输入 Apple 账号和密码。"); return false }
        isBusy = true
        verificationSubmitted = false
        defer { isBusy = false; finishVerification(nil) }
        do {
            let lock = try SigningOperationLock()
            defer { withExtendedLifetime(lock) {} }
            try AppleAccountStore.checkAvailability()
            let anisette = try await LocalAnisetteProvider.fetch { self.status = $0 }
            status = L10n.tr("正在向 Apple 登录…")
            let (account, session) = try await authenticate(email: email, password: password,
                anisette: anisette, interactive: true)
            let teams = try await AltAppleBridge.teams(account: account, session: session)
            guard !teams.isEmpty else { throw AutoSignError.command(L10n.tr("此 Apple 账号没有可用的开发者团队，请先在 Apple 开发者网站完成免费账号设置。")) }
            let credentials = AppleAccountCredentials(email: email, password: password, dsid: session.dsid,
                authToken: session.authToken, firstName: account.firstName, lastName: account.lastName, authenticatedAt: Date(),
                authenticationProvider: LocalAnisetteProvider.providerID,
                developerIdentity: try DeveloperSessionIdentity.capture(from: session))
            let value = IndependentAccountSummary(email: email, name: account.name,
                teams: teams.map { IndependentTeam(id: $0.identifier, name: $0.name, isFree: $0.type == .free) },
                authenticatedAt: credentials.authenticatedAt)
            var configuration = try Self.loadConfiguration(preferences: preferences)
            configuration.upsert(value, selectForNewInstall: selectForNewInstall)
            _ = try configuration.validated()
            try AppleAccountStore.save(credentials)
            try Self.saveConfiguration(configuration, preferences: preferences)
            apply(configuration)
            status = L10n.tr("登录成功；已启用独立签发和锁屏续签。请完成一次锁屏真机验证。")
            return true
        } catch {
            status = AppleAuthenticationFailure.message(for: error,
                usingWindowsService: WindowsAnisetteProvider.configuredURL != nil,
                verificationSubmitted: verificationSubmitted)
            return false
        }
    }

    nonisolated static func appleErrorCode(_ error: Error) -> Int? {
        let error = error as NSError
        if error.domain == ALTUnderlyingAppleAPIErrorDomain { return error.code }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? Error { return appleErrorCode(underlying) }
        return nil
    }

    func configureWindowsAnisette(_ input: String?) {
        guard !isBusy, !configurationLoadFailed, accounts.isEmpty else { return }
        if let input {
            guard let url = WindowsAnisetteProvider.validatedURL(input) else {
                status = L10n.tr("请输入自托管 Windows Anisette v3 服务的 HTTPS 根地址；本机服务可用 http://127.0.0.1:端口。不含路径、账号、密码或查询参数。"); return
            }
            preferences.set(url.absoluteString, forKey: WindowsAnisetteProvider.serverKey)
            status = L10n.tr("已选择 \(url.host ?? "")；登录时将向此服务发送独立的设备认证资料，账号密码和验证码只发送给 Apple。")
        } else {
            preferences.removeObject(forKey: WindowsAnisetteProvider.serverKey)
            status = L10n.tr("已选择本机设备认证；当前 Apple 可能拒绝此方式并返回 -80045。")
        }
    }

    func submitVerification(_ code: String) {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.count == 6, code.allSatisfy(\.isNumber) else { status = L10n.tr("请输入六位验证码。"); return }
        verificationSubmitted = verificationSubmitted || verificationReply != nil
        finishVerification(code)
        status = L10n.tr("正在验证…")
    }

    func cancelVerification() { finishVerification(nil) }

    private func finishVerification(_ code: String?) {
        verificationTimeout?.cancel(); verificationTimeout = nil
        let reply = verificationReply
        verificationReply = nil
        needsVerification = false
        reply?(code)
    }

    func signOut() {
        guard let summary else { return }
        signOut(accountID: summary.id)
    }

    func signOut(accountID: String) {
        guard !isBusy, !configurationLoadFailed else { return }
        do {
            let lock = try SigningOperationLock()
            defer { withExtendedLifetime(lock) {} }
            var configuration = try Self.loadConfiguration(preferences: preferences)
            let id = AppleAccountStore.normalizedEmail(accountID)
            guard let target = configuration.accounts.first(where: { $0.id == id }) else { return }
            configuration.remove(target.id)
            try AppleAccountStore.remove(email: target.email)
            try Self.saveConfiguration(configuration, preferences: preferences)
            apply(configuration)
            status = L10n.tr("已退出所选独立账号；其他账号、签名证书和已安装应用保留。")
        } catch { status = error.localizedDescription }
    }

    func authenticate(email: String, password: String, anisette: ALTAnisetteData,
                      interactive: Bool) async throws -> (ALTAccount, ALTAppleAPISession) {
        ALTAppleAPI.shared.anisetteDataRefreshHandler = { reply in
            let completion = AltAppleBridge.Transfer(reply)
            Task { @MainActor in
                do { completion.value(try await LocalAnisetteProvider.fetch(), nil) }
                catch { completion.value(nil, error as NSError) }
            }
        }
        ALTAppleAPI.shared.anisetteDataResyncHandler = { sim, reply in
            let completion = AltAppleBridge.Transfer(reply)
            Task { @MainActor in
                do {
                    let remote = try await WindowsAnisetteProvider.shared.resync(sim: sim)
                    ALTAppleAPI.shared.authenticationUserAgent = remote.userAgent
                    completion.value(remote.makeAnisetteData(), nil)
                } catch { completion.value(nil, error as NSError) }
            }
        }
        let result: AltAppleBridge.Transfer<(ALTAccount, ALTAppleAPISession)> = try await withCheckedThrowingContinuation { continuation in
            ALTAppleAPI.shared.authenticate(appleID: email, password: password, anisetteData: anisette,
                verificationHandler: { reply in
                    let transferred = AltAppleBridge.Transfer(reply)
                    Task { @MainActor in
                        guard interactive else { transferred.value(nil); return }
                        self.verificationReply = transferred.value
                        self.needsVerification = true
                        self.status = L10n.tr("Apple 已发送验证码，请在下方输入。")
                        self.verificationTimeout = Task { @MainActor in
                            do { try await Task.sleep(for: .seconds(300)) } catch { return }
                            self.finishVerification(nil)
                        }
                    }
                }, completionHandler: { account, session, error in
                    if let error { continuation.resume(throwing: error) }
                    else if let account, let session { continuation.resume(returning: .init((account, session))) }
                    else { continuation.resume(throwing: IndependentAccountError.invalidResponse) }
                })
        }
        return result.value
    }
}

/// ObjC API callbacks transfer ownership into the main-actor signing coordinator.
enum AltAppleBridge {
    struct Transfer<Value>: @unchecked Sendable {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    @MainActor static func value<T>(_ operation: (@escaping @Sendable (T?, Error?) -> Void) -> Void) async throws -> T {
        let result: Transfer<T> = try await withCheckedThrowingContinuation { continuation in
            operation { value, error in
                if let error { continuation.resume(throwing: error) }
                else if let value { continuation.resume(returning: .init(value)) }
                else { continuation.resume(throwing: IndependentAccountError.invalidResponse) }
            }
        }
        return result.value
    }

    @MainActor static func teams(account: ALTAccount, session: ALTAppleAPISession) async throws -> [ALTTeam] {
        try await value { ALTAppleAPI.shared.fetchTeams(for: account, session: session, completionHandler: $0) }
    }
}
