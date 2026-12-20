import AutoSignLocalization
import AppKit
import Foundation

@MainActor
final class AppModel: ObservableObject {
    @Published var deviceKind: DeviceKind = .iPhone
    @Published var devices: [AppleDevice] = []
    @Published private(set) var removedDevices: [RemovedDevice]
    @Published private(set) var selectedDeviceID: String? {
        didSet {
            if selectedDeviceID != oldValue { memoryLimitOverrides.removeAll() }
        }
    }
    @Published private var memoryLimitOverrides: [String: Bool] = [:]
    @Published private(set) var selectedApps: [SourceAppSelection] = []
    @Published private(set) var managedApps: [String: StoreRecord] = [:]
    @Published private(set) var availableUpdates: [StoreAppUpdate] = []
    @Published private(set) var operationItems: [RefreshItem] = []
    @Published var profileURL: URL?
    @Published var identities: [SigningIdentity] = []
    @Published var selectedIdentityID: String?
    @Published var stage: InstallStage = .idle
    @Published var detail = L10n.tr("选择一台设备，再选择源中的应用")
    @Published var isRefreshing = false
    @Published var pairingDeviceID: String?
    @Published private(set) var profileOnlyRefresh = false
    @Published var autoRefreshEnabled = BackgroundRefreshManager.isInstalled
    @Published private(set) var isChangingAutoRefresh = false
    @Published var lastBackgroundStatus = BackgroundRefreshManager.lastStatus
    let sourceLibrary: SourceLibraryModel
    private let preferences: UserDefaults
    private let dependencies: DeviceAppBatch.Dependencies
    private let isStoreBusy: @MainActor () -> Bool
    static let selectedDevicePreferenceKey = "installationDeviceUDID"

    @Published var accountStatus = AccountStatus()
    @Published private(set) var xcodeTeams: [XcodeSigningTeam] = []
    @Published private(set) var selectedXcodeTeamID: String
    @Published private(set) var xcodeTeamsError: String?
    @Published private(set) var xcodeTeamAliases: [String: String]
    static let xcodeTeamAliasesKey = "xcodeSigningTeamAliases"
    @Published var renewalStatuses: [RefreshStatus] = []
    @Published var appRenewalStatuses: [String: [AppRenewalStatus]] = [:]
    @Published var renewalLibraryError: String?
    @Published var nextBackgroundCheck: Date?
    @Published var schedulerStatus = L10n.tr("正在检查后台任务…")

    func refreshDashboard() async {
        accountStatus = await AccountStatus.inspect()
        do {
            xcodeTeams = try await XcodeSigningTeams.discover()
            xcodeTeamsError = nil
        } catch {
            xcodeTeams = []
            xcodeTeamsError = error.localizedDescription
        }
        autoRefreshEnabled = BackgroundRefreshManager.isInstalled
        lastBackgroundStatus = BackgroundRefreshManager.lastStatus
        nextBackgroundCheck = (preferences.object(forKey: "backgroundCheckStarted") as? Date)?.addingTimeInterval(RefreshStatusStore.interval)
        let removedUDIDs = DeviceRemovalStore.removedUDIDs(from: preferences)
        let targets = DeviceSelectionStore.load(from: preferences).filter { !removedUDIDs.contains($0) }
        do {
            let records = try dependencies.records().filter { targets.contains($0.app.deviceUDID) }
            appRenewalStatuses = Dictionary(grouping: records, by: { $0.app.deviceUDID }).mapValues { records in
                records.sorted { $0.app.expiration < $1.app.expiration }.map {
                    AppRenewalStatus(app: $0.app, status: RefreshStatusStore.loadApp($0.app, preferences: preferences))
                }
            }
            renewalLibraryError = nil
        } catch {
            appRenewalStatuses = [:]
            renewalLibraryError = error.localizedDescription
        }
        renewalStatuses = targets.map { udid in
            var status = RefreshStatusStore.load(udid, preferences: preferences) ?? RefreshStatus(id: udid, name: udid)
            if let device = devices.first(where: { $0.udid == udid }) { status.name = device.name }
            let apps = appRenewalStatuses[udid] ?? []
            status.expiration = apps.map(\.app.expiration).min()
            status.nextEligible = status.expiration?.addingTimeInterval(-BackgroundRefreshCoordinator.renewalWindow)
            return status
        }
        if let device = selectedDevice {
            do {
                let apps = try await DeviceAppBatch.managedApps(on: device, dependencies: dependencies)
                if selectedDevice?.udid == device.udid {
                    managedApps = apps
                    memoryLimitOverrides = memoryLimitOverrides.filter { apps[$0.key]?.increasedMemoryLimit != $0.value }
                }
            } catch {
                if selectedDevice?.udid == device.udid {
                    managedApps = [:]
                    renewalLibraryError = error.localizedDescription
                }
            }
        } else { managedApps = [:] }
        await refreshAvailableUpdates()
        if autoRefreshEnabled {
            let result = try? await ProcessRunner.run("/bin/launchctl", ["print", "gui/\(getuid())/\(BackgroundRefreshManager.label)"])
            schedulerStatus = result?.status == 0 ? L10n.tr("后台任务已加载 · 每 30 分钟检查") : L10n.tr("后台任务未加载，请关闭再开启自动续签")
        } else { schedulerStatus = L10n.tr("后台自动续签已关闭") }
    }

    private var didInitializeDeviceSelection = false
    private var updateCheckGeneration = UUID()

    func refreshAvailableUpdates() async {
        let generation = UUID()
        updateCheckGeneration = generation
        guard let device = selectedDevice else { availableUpdates = []; return }
        do {
            let records = try dependencies.records().filter { $0.app.deviceUDID == device.udid }
            let updates = await StoreUpdateDetector.updates(records: records, sources: sourceLibrary.sources)
            guard updateCheckGeneration == generation, selectedDevice?.udid == device.udid else { return }
            availableUpdates = updates
        } catch {
            if updateCheckGeneration == generation { availableUpdates = [] }
        }
    }

    var filteredDevices: [AppleDevice] { devices.filter { $0.kind == deviceKind } }
    var selectedDevice: AppleDevice? { devices.first { $0.id == selectedDeviceID } }
    var isBusy: Bool { stage.isRunning || pairingDeviceID != nil || isRefreshing }
    var canManageDevices: Bool { !isBusy && !sourceLibrary.isBusy && !isChangingAutoRefresh }
    var completedAppCount: Int { operationItems.filter { $0.state == .completed }.count }
    var hasNewInstallSigningConfiguration: Bool {
        if (try? IndependentAccountModel.selectedAccount(preferences: preferences)) != nil { return true }
        if !selectedXcodeTeamID.isEmpty { return xcodeTeams.contains { $0.id == selectedXcodeTeamID } }
        return profileURL != nil
    }
    var newInstallSigningDescription: String {
        if let account = try? IndependentAccountModel.selectedAccount(preferences: preferences) {
            return "AutoSign · \(account.email)"
        }
        if !selectedXcodeTeamID.isEmpty {
            if let team = xcodeTeams.first(where: { $0.id == selectedXcodeTeamID }) {
                return "Xcode · \(displayName(for: team)) · \(team.id)"
            }
            return L10n.tr("所选 Xcode 团队 \(selectedXcodeTeamID) 不可用，请刷新签名设置")
        }
        return profileURL?.lastPathComponent ?? L10n.tr("首次安装前，请先选择签名账号或描述文件")
    }

    func selectXcodeTeam(_ id: String) {
        guard !isBusy, id.isEmpty || xcodeTeams.contains(where: { $0.id == id }) else { return }
        selectedXcodeTeamID = id
        preferences.set(id, forKey: XcodeSigningTeams.selectedTeamKey)
    }

    func displayName(for team: XcodeSigningTeam) -> String {
        SigningAccountChoice.normalizedAlias(xcodeTeamAliases[team.id] ?? "") ?? team.name
    }

    func setXcodeTeamAlias(_ value: String, for id: String) {
        guard !isBusy, XcodeSigningTeams.isValidTeamID(id) else { return }
        xcodeTeamAliases[id] = SigningAccountChoice.normalizedAlias(value)
        preferences.set(xcodeTeamAliases, forKey: Self.xcodeTeamAliasesKey)
    }

    private func canStartDeviceOperation(requiresIdleCatalog: Bool = true) -> Bool {
        selectedDevice?.isReadyForInstallation == true && !isBusy && !isStoreBusy()
            && sourceLibrary.canBeginDeviceOperation(requiresIdleCatalog: requiresIdleCatalog)
    }

    var canInstallLocalIPA: Bool { canStartDeviceOperation(requiresIdleCatalog: false) }

    var canInstall: Bool {
        canStartDeviceOperation() && !selectedApps.isEmpty
            && selectedApps.allSatisfy { selection in
                sourceLibrary.sources.contains { source in
                    source.id == selection.sourceURL
                        && source.catalog.apps.contains { $0.id == selection.id && $0.latestVersion != nil }
                }
            }
            && (hasNewInstallSigningConfiguration || selectedApps.allSatisfy { managedApps[$0.id] != nil })
    }
    var canRefreshApps: Bool {
        canStartDeviceOperation() && !selectedApps.isEmpty
            && selectedApps.allSatisfy { managedApps[$0.id] != nil && memoryLimitOverrides[$0.id] == nil }
    }

    // A previously signed IPA may already have the installed, team-specific ID.
    private func sourceID(for bundleID: String) -> String {
        if managedApps[bundleID] != nil { return bundleID }
        return managedApps.first { $0.value.app.bundleIdentifier == bundleID }?.key ?? bundleID
    }

    func increasedMemoryLimit(for bundleID: String) -> Bool {
        let id = sourceID(for: bundleID)
        return memoryLimitOverrides[id] ?? managedApps[id]?.increasedMemoryLimit ?? false
    }

    func setIncreasedMemoryLimit(_ enabled: Bool, for bundleID: String) {
        guard !isBusy, selectedDevice != nil else { return }
        let id = sourceID(for: bundleID)
        memoryLimitOverrides[id] = enabled == (managedApps[id]?.increasedMemoryLimit ?? false) ? nil : enabled
    }

    init(performInitialRefresh: Bool = true, preferences: UserDefaults = .standard,
         sourceLibrary: SourceLibraryModel? = nil, dependencies: DeviceAppBatch.Dependencies = .init(),
         initialXcodeTeams: [XcodeSigningTeam] = [], isStoreBusy: @escaping @MainActor () -> Bool = { false }) {
        self.preferences = preferences
        self.sourceLibrary = sourceLibrary ?? .shared
        self.dependencies = dependencies
        self.isStoreBusy = isStoreBusy
        xcodeTeams = initialXcodeTeams
        selectedXcodeTeamID = preferences.string(forKey: XcodeSigningTeams.selectedTeamKey) ?? ""
        xcodeTeamAliases = preferences.dictionary(forKey: Self.xcodeTeamAliasesKey) as? [String: String] ?? [:]
        removedDevices = DeviceRemovalStore.load(from: preferences)
        if let path = preferences.string(forKey: "profilePath"), FileManager.default.fileExists(atPath: path) {
            profileURL = URL(fileURLWithPath: path)
        }
        selectedIdentityID = preferences.string(forKey: "identityID")
        if performInitialRefresh { Task { await refresh() } }
    }

    func updateDevices(_ available: [AppleDevice]) {
        guard !stage.isRunning else { return }
        removedDevices = DeviceRemovalStore.load(from: preferences)
        let removedUDIDs = Set(removedDevices.map(\.udid))
        let available = available.filter { !removedUDIDs.contains($0.udid) }
        let previousUDID = selectedDevice?.udid
        let desiredUDID = previousUDID ?? preferences.string(forKey: Self.selectedDevicePreferenceKey)
            ?? (didInitializeDeviceSelection ? nil : DeviceSelectionStore.load(from: preferences).first)
        devices = available
        var target = available.first { $0.udid == desiredUDID }
        if target == nil && !didInitializeDeviceSelection && desiredUDID == nil {
            target = available.first(where: \.isReadyForInstallation) ?? available.first
        }
        didInitializeDeviceSelection = true
        selectedDeviceID = target?.id
        profileOnlyRefresh = target.map { ProfileRefreshPolicy.profileOnly(on: $0.udid, preferences: preferences) } ?? false
        if previousUDID != target?.udid {
            selectedApps = []
            operationItems = []
            managedApps = [:]
            availableUpdates = []
        }
        if let target {
            deviceKind = target.kind
            preferences.set(target.udid, forKey: Self.selectedDevicePreferenceKey)
        }
    }

    func refresh() async {
        guard !isRefreshing, !stage.isRunning else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let removedUDIDs = DeviceRemovalStore.removedUDIDs(from: preferences)
            async let foundDevices = DeviceService.connectedDevices(excluding: removedUDIDs)
            async let foundIdentities = SigningService.identities()
            let available = try await foundDevices
            identities = try await foundIdentities
            updateDevices(available)
            if !identities.contains(where: { $0.id == selectedIdentityID }) { selectedIdentityID = identities.first?.id }
            if profileURL == nil || !FileManager.default.fileExists(atPath: profileURL?.path ?? "") {
                profileURL = await SigningService.bestInstalledProfileURL(for: selectedDevice)
                if let profileURL { preferences.set(profileURL.path, forKey: "profilePath") }
            }
            await refreshDashboard()
            detail = devices.isEmpty ? L10n.tr("未发现设备，请通过 USB 连接并在设备上点“信任”") : L10n.tr("已刷新设备和签名证书")
        } catch {
            stage = .failed(error.localizedDescription)
            detail = error.localizedDescription
        }
    }

    func changeKind(_ kind: DeviceKind) {
        guard !isBusy else { return }
        deviceKind = kind
        if selectedDevice?.kind != kind {
            selectedDeviceID = nil
            profileOnlyRefresh = false
            preferences.removeObject(forKey: Self.selectedDevicePreferenceKey)
            managedApps = [:]
            availableUpdates = []
            clearAppSelection()
            detail = L10n.tr("请选择一台 \(kind.title)")
        }
    }

    func selectDevice(_ device: AppleDevice) {
        guard !isBusy, devices.contains(where: { $0.id == device.id }) else { return }
        if selectedDevice?.udid != device.udid {
            clearAppSelection()
            managedApps = [:]
            availableUpdates = []
        }
        selectedDeviceID = device.id
        profileOnlyRefresh = ProfileRefreshPolicy.profileOnly(on: device.udid, preferences: preferences)
        deviceKind = device.kind
        preferences.set(device.udid, forKey: Self.selectedDevicePreferenceKey)
        stage = .idle
        detail = device.isReadyForInstallation
            ? L10n.tr("已选择 \(device.name)，请选择要安装或续签的应用")
            : L10n.tr("已选择 \(device.name)：\(device.statusText)")
        Task { await refreshDashboard() }
    }

    func removeDevice(udid: String, name: String) {
        guard canManageDevices, !udid.isEmpty else { return }
        do {
            try DeviceRemovalStore.remove(udid: udid, name: name, preferences: preferences)
            if selectedDevice?.udid == udid || preferences.string(forKey: Self.selectedDevicePreferenceKey) == udid {
                selectedDeviceID = nil
                preferences.removeObject(forKey: Self.selectedDevicePreferenceKey)
                profileOnlyRefresh = false
                managedApps = [:]
                availableUpdates = []
                clearAppSelection()
            }
            // Removing the current device leaves selection empty until the user chooses another one.
            didInitializeDeviceSelection = true
            devices.removeAll { $0.udid == udid }
            removedDevices = DeviceRemovalStore.load(from: preferences)
            renewalStatuses.removeAll { $0.id == udid }
            appRenewalStatuses.removeValue(forKey: udid)
            detail = L10n.tr("已移除设备 \(name)，可在设备管理中恢复")
        } catch {
            stage = .failed(error.localizedDescription)
            detail = error.localizedDescription
        }
    }

    func restoreDevice(_ device: RemovedDevice) async {
        guard canManageDevices else { return }
        do {
            try DeviceRemovalStore.restore(device.udid, preferences: preferences)
            removedDevices = DeviceRemovalStore.load(from: preferences)
            await refresh()
        } catch {
            stage = .failed(error.localizedDescription)
            detail = error.localizedDescription
        }
    }

    func isAppSelected(_ app: SourceApp, in source: SavedAppSource) -> Bool {
        selectedApps.contains { $0.id == app.id && $0.sourceURL == source.id }
    }

    func setProfileOnlyRefresh(_ enabled: Bool) {
        guard !isBusy, let device = selectedDevice else { return }
        ProfileRefreshPolicy.setProfileOnly(enabled, on: device.udid, preferences: preferences)
        profileOnlyRefresh = enabled
    }

    func toggleApp(_ app: SourceApp, in source: SavedAppSource) {
        guard !isBusy, !sourceLibrary.isBusy, selectedDevice != nil else { return }
        if isAppSelected(app, in: source) { selectedApps.removeAll { $0.id == app.id } }
        else {
            // The same application from two sources must never be installed twice in one batch.
            selectedApps.removeAll { $0.id == app.id }
            selectedApps.append(SourceAppSelection(sourceURL: source.id, app: app))
        }
        operationItems = []
        stage = .idle
        detail = L10n.tr("已为 \(selectedDevice?.name ?? L10n.tr("当前设备")) 选择 \(selectedApps.count) 个应用")
    }

    func removeSelectedApp(_ id: String) {
        guard !isBusy else { return }
        selectedApps.removeAll { $0.id == id }
        operationItems = []
        stage = .idle
    }

    func reconcileSelectedApps() {
        guard !isBusy else { return }
        selectedApps.removeAll { selection in
            !sourceLibrary.sources.contains { source in
                source.id == selection.sourceURL && source.catalog.apps.contains { $0.id == selection.id }
            }
        }
    }

    func clearAppSelection() {
        guard !isBusy else { return }
        selectedApps = []
        operationItems = []
        stage = .idle
    }

    func pair(_ device: AppleDevice) {
        guard !isBusy else { return }
        selectDevice(device)
        pairingDeviceID = device.id
        stage = .idle
        detail = L10n.tr("正在发起配对，请保持 \(device.name) 解锁并留意设备上的确认提示…")
        Task {
            defer { pairingDeviceID = nil }
            do {
                try await DeviceService.pair(device)
                detail = L10n.tr("配对成功，正在刷新设备状态…")
                await refresh()
                if let refreshed = devices.first(where: { $0.udid == device.udid }),
                   !refreshed.developerModeEnabled {
                    detail = L10n.tr("配对成功；请在设备的“设置 → 隐私与安全性 → 开发者模式”中开启开发者模式")
                }
            } catch {
                stage = .failed(error.localizedDescription)
                detail = error.localizedDescription
            }
        }
    }

    func chooseProfile() {
        guard !isBusy else { return }
        let panel = NSOpenPanel()
        panel.title = L10n.tr("选择描述文件")
        panel.allowedContentTypes = [.init(filenameExtension: "mobileprovision")!]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            profileURL = url
            preferences.set(url.path, forKey: "profilePath")
            detail = L10n.tr("已选择描述文件 \(url.lastPathComponent)")
        }
    }

    func rememberIdentity(_ id: String?) {
        guard !isBusy else { return }
        selectedIdentityID = id
        preferences.set(id, forKey: "identityID")
    }

    @discardableResult
    func perform(_ operation: DeviceAppOperation) -> Task<Void, Never>? {
        guard operation == .install ? canInstall : canRefreshApps, let device = selectedDevice,
              sourceLibrary.beginDeviceOperation() else { return nil }
        let selections = selectedApps.map {
            SourceAppSelection(sourceURL: $0.sourceURL, app: $0.app, increasedMemoryLimit: memoryLimitOverrides[$0.id])
        }
        let items = selections.map {
            RefreshItem(id: $0.id, name: $0.app.name, state: .queued, message: L10n.tr("等待\(operation.title)"))
        }
        return perform(operation, on: device, items: items) { [self] progress in
            await DeviceAppBatch.run(selections, operation: operation, on: device, library: sourceLibrary,
                                     preferences: preferences, dependencies: dependencies, itemChanged: progress)
        }
    }

    @discardableResult
    func installLocalIPA(at url: URL, bundleID: String? = nil) -> Task<Void, Never>? {
        guard canInstallLocalIPA, let device = selectedDevice,
              sourceLibrary.beginDeviceOperation(requiresIdleCatalog: false) else { return nil }
        let item = RefreshItem(id: UUID().uuidString, name: url.lastPathComponent, state: .queued, message: L10n.tr("等待安装"))
        let options = IPAInstallOptions(expectedBundleIdentifier: bundleID,
            increasedMemoryLimit: bundleID.flatMap { memoryLimitOverrides[sourceID(for: $0)] })
        return perform(.install, on: device, items: [item]) { [self] progress in
            let result = await DeviceAppBatch.installLocalIPA(at: url, item: item, on: device, preferences: preferences,
                                                             options: options, dependencies: dependencies, itemChanged: progress)
            return [result]
        }
    }

    private func perform(_ operation: DeviceAppOperation, on device: AppleDevice, items: [RefreshItem],
                         run: @escaping @MainActor (@escaping @MainActor @Sendable (RefreshItem) -> Void) async -> [RefreshItem]) -> Task<Void, Never> {
        operationItems = items
        // Reserve the interface synchronously so a second click cannot start another batch.
        stage = .preparing
        detail = L10n.tr("正在为 \(device.name) \(operation.title) \(items.count) 个应用…")
        return Task { [self] in
            defer {
                sourceLibrary.endDeviceOperation()
                reconcileSelectedApps()
            }
            let results = await run { [weak self] item in
                guard let self, let index = self.operationItems.firstIndex(where: { $0.id == item.id }) else { return }
                self.operationItems[index] = item
                self.detail = "\(device.name) · \(item.name)：\(item.message)"
            }
            let completed = results.filter { $0.state == .completed }.count
            let failures = results.filter { $0.state == .failed }
            if completed > 0 {
                // Changing the current device must not remove earlier installations from automatic renewal.
                var targets = DeviceSelectionStore.load(from: preferences)
                if !targets.contains(device.udid) { targets.append(device.udid) }
                DeviceSelectionStore.save(targets, to: preferences)
                let pending = DeviceSelectionStore.loadPending(from: preferences).filter { $0 != device.udid }
                DeviceSelectionStore.savePending(pending, to: preferences)
            }
            RefreshStatusStore.record(device.udid, name: device.name,
                state: L10n.tr("手动\(operation.title)：成功 \(completed)，失败 \(failures.count)"),
                failure: failures.isEmpty ? nil : failures.map { "\($0.name)：\($0.message)" }.joined(separator: "；"),
                success: completed > 0, preferences: preferences)
            await refreshDashboard()
            stage = failures.isEmpty ? .finished : .failed(failures.map(\.message).joined(separator: "；"))
            detail = L10n.tr("\(device.name)：\(operation.title)完成 \(completed)/\(items.count) 个应用")
                + (failures.isEmpty ? "" : L10n.tr("，\(failures.count) 个失败，详见处理结果"))
        }
    }

    func setAutoRefreshEnabled(_ enabled: Bool) {
        guard !isBusy, !isChangingAutoRefresh else { return }
        isChangingAutoRefresh = true
        Task {
            defer { isChangingAutoRefresh = false }
            do {
                if enabled {
                    guard await LocalNetworkAccess.shared.check() else {
                        throw AutoSignError.command(L10n.tr("请先在前台完成本地网络授权与检查，再开启自动续签。"))
                    }
                    await BackgroundRefreshManager.authorizeNotifications()
                    try await BackgroundRefreshManager.install()
                    lastBackgroundStatus = L10n.tr("后台自动续签已开启")
                } else {
                    try await BackgroundRefreshManager.uninstall()
                    lastBackgroundStatus = L10n.tr("后台自动续签已关闭")
                }
                autoRefreshEnabled = BackgroundRefreshManager.isInstalled
                await refreshDashboard()
            } catch {
                autoRefreshEnabled = BackgroundRefreshManager.isInstalled
                lastBackgroundStatus = error.localizedDescription
                stage = .failed(error.localizedDescription)
            }
        }
    }

}
