import AutoSignLocalization
import AppKit
import Foundation
import Network
import Security
import SystemConfiguration

@MainActor
final class StoreServer: ObservableObject {
    typealias ProgressHandler = @MainActor @Sendable (String, SourceDownloadProgress?) -> Void
    typealias SourceInstaller = @MainActor @Sendable (StoreInstallRequest, SourceAppVersion, @escaping ProgressHandler) async throws -> Date
    typealias UploadedIPAInstaller = @MainActor (URL, String, UserDefaults, IPAInstallOptions, @escaping @MainActor @Sendable (String) -> Void) async throws -> Date
    static let shared = StoreServer(sourceLibrary: .shared)
    static let port: UInt16 = 8091
    @Published private(set) var isEnabled = false
    @Published private(set) var status = L10n.tr("局域网服务已关闭")
    @Published private var workerBusy = false
    var isBusy: Bool { workerBusy || uploadingConnection != nil || sourceLibrary.isPerformingDeviceOperation }
    @Published private(set) var token = ""
    private var listener: NWListener?
    private var connections: [UUID: StoreHTTPConnection] = [:]
    @Published private var uploadingConnection: UUID?
    private var jobs: [RefreshJob] = []
    private var worker: Task<Void, Never>?
    private var sourceMonitor: Task<Void, Never>?
    private var devices: [AppleDevice] = []
    private var lastDeviceCheck = Date.distantPast
    private let devicesProvider: @Sendable () async throws -> [AppleDevice]
    private let sourceLibrary: SourceLibraryModel
    private let installExecutor: SourceInstaller?
    private let uploadedIPAInstaller: UploadedIPAInstaller
    private let preferences: UserDefaults
    private let jobsDirectory: URL?
    private let recordsProvider: @MainActor () throws -> [StoreRecord]

    init(preferences: UserDefaults = .standard, jobsDirectory: URL? = nil, sourceLibrary: SourceLibraryModel? = nil,
         devicesProvider: @escaping @Sendable () async throws -> [AppleDevice] = { try await DeviceService.connectedDevices() },
         installExecutor: SourceInstaller? = nil,
         uploadedIPAInstaller: @escaping UploadedIPAInstaller = StoreInstallService.installUploadedIPA,
         recordsProvider: @escaping @MainActor () throws -> [StoreRecord] = { try StoreLibrary.records() }) {
        self.sourceLibrary = sourceLibrary ?? SourceLibraryModel(preferences: preferences)
        self.installExecutor = installExecutor
        self.uploadedIPAInstaller = uploadedIPAInstaller
        self.devicesProvider = devicesProvider
        self.preferences = preferences
        self.jobsDirectory = jobsDirectory
        self.recordsProvider = recordsProvider
        isEnabled = preferences.bool(forKey: "storeServerEnabled")
        token = preferences.string(forKey: "storeServerToken") ?? ""
        do {
            if token.isEmpty { try replaceToken() }
            let file = try jobFile()
            if FileManager.default.fileExists(atPath: file.path) {
                jobs = StoreJobPlanner.recoverInterrupted(try StoreJSON.decoder().decode([RefreshJob].self, from: Data(contentsOf: file)))
                try persistJobs()
            }
        } catch { status = L10n.tr("读取服务配置失败：\(error.localizedDescription)"); isEnabled = false }
    }

    var address: String {
        let hostname = SCDynamicStoreCopyLocalHostName(nil) as String? ?? "Mac"
        return "http://\(hostname).local:\(Self.port)"
    }

    func startIfEnabled() { if isEnabled { start() } }

    func setEnabled(_ enabled: Bool) {
        guard !isBusy else { return }
        isEnabled = enabled
        preferences.set(enabled, forKey: "storeServerEnabled")
        if enabled { start() }
        else {
            sourceMonitor?.cancel(); sourceMonitor = nil
            listener?.cancel(); listener = nil
            for connection in Array(connections.values) { connection.close() }
            status = L10n.tr("局域网服务已关闭")
        }
    }

    func rotateToken() {
        do { try replaceToken() } catch { status = error.localizedDescription }
    }

    private func replaceToken() throws {
        var bytes = [UInt8](repeating: 0, count: 24)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw AutoSignError.command(L10n.tr("无法生成配对密钥。"))
        }
        token = bytes.map { String(format: "%02x", $0) }.joined()
        preferences.set(token, forKey: "storeServerToken")
    }

    private func start() {
        guard listener == nil, !token.isEmpty else { return }
        do {
            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = false
            let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: Self.port)!)
            listener.service = NWListener.Service(name: "AutoSign · \(Host.current().localizedName ?? "Mac")", type: "_autosign._tcp")
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch state {
                    case .ready: self.status = L10n.tr("局域网服务运行中 · 端口 \(Self.port)")
                    case .failed(let error):
                        self.status = L10n.tr("局域网服务启动失败：\(error.localizedDescription)")
                        self.listener?.cancel(); self.listener = nil
                        self.sourceMonitor?.cancel(); self.sourceMonitor = nil
                    default: break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [weak self] in self?.accept(connection) }
            }
            self.listener = listener
            status = L10n.tr("正在启动局域网服务…")
            listener.start(queue: .main)
            startSourceMonitoring()
        } catch { status = L10n.tr("局域网服务启动失败：\(error.localizedDescription)") }
    }

    private func startSourceMonitoring() {
        guard sourceMonitor == nil else { return }
        sourceMonitor = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isEnabled else { return }
                await self.checkSourcesIfDue()
                do { try await Task.sleep(for: .seconds(60)) }
                catch { return }
            }
        }
    }

    @discardableResult
    func checkSourcesIfDue(at now: Date = Date()) async -> Bool {
        guard !isBusy else { return false }
        return await sourceLibrary.checkSourcesIfDue(at: now)
    }

    private func snapshot() async throws -> StoreSnapshot {
        if Date().timeIntervalSince(lastDeviceCheck) > 10 {
            devices = try await devicesProvider()
            lastDeviceCheck = Date()
        }
        let removedUDIDs = DeviceRemovalStore.removedUDIDs(from: preferences)
        let records = try recordsProvider().filter { !removedUDIDs.contains($0.app.deviceUDID) }
        let updates = await StoreUpdateDetector.updates(records: records, sources: sourceLibrary.sources)
        return StoreSnapshot(protocolVersion: 1, serverName: Host.current().localizedName ?? "AutoSign Mac",
            devices: devices.filter { $0.isPaired && !removedUDIDs.contains($0.udid) }.map {
                StoreDevice(id: $0.udid, name: $0.name, model: $0.marketingName, isConnected: $0.isConnected, isReady: $0.isReadyForInstallation)
            }, apps: records.map(\.app), recentJobs: jobs,
            capabilities: ["sources", "install", "updates", "profile-refresh", "install-ipa", "increased-memory-limit"],
            availableUpdates: updates, sourceCheck: sourceLibrary.checkStatus)
    }

    func accept(_ connection: NWConnection) {
        guard connections.count < 16 else { connection.cancel(); return }
        let id = UUID()
        let client = StoreHTTPConnection(connection: connection, authorizeUpload: { [weak self] request in
            guard let self else { throw StoreHTTPError(status: 503, message: L10n.tr("服务已停止。")) }
            try self.authenticate(request)
            let target = try self.uploadTarget(request)
            guard self.uploadingConnection == nil else {
                throw StoreHTTPError(status: 409, message: L10n.tr("Mac 正在接收另一个 IPA，请稍后重试。"))
            }
            // A retry may match an already running job. Verify its digest once the body arrives.
            if !self.jobs.contains(where: { $0.requestID == target.requestID }) {
                try self.requireIdleInstallWorker()
            }
            self.uploadingConnection = id
        }, handler: { [weak self] request in
            guard let self else { return .error(503, L10n.tr("服务已停止。")) }
            return await self.handle(request)
        }, onClose: { [weak self] in
            if self?.uploadingConnection == id { self?.uploadingConnection = nil }
            self?.connections.removeValue(forKey: id)
        })
        connections[id] = client
        client.start()
    }

    private func authenticate(_ request: StoreHTTPRequest) throws {
        guard !token.isEmpty, request.headers["authorization"] == "Bearer \(token)" else {
            throw StoreHTTPError(status: 401, message: L10n.tr("配对密钥无效。"))
        }
    }

    private func uploadTarget(_ request: StoreHTTPRequest) throws -> (requestID: String, deviceUDID: String, increasedMemoryLimit: Bool?) {
        let memory = request.headers["x-increased-memory-limit"]
        guard let id = request.headers["x-request-id"], UUID(uuidString: id) != nil,
              memory == nil || memory == "true" || memory == "false",
              let device = request.headers["x-device-udid"], !device.isEmpty else {
            throw StoreHTTPError(status: 400, message: L10n.tr("安装参数或请求编号无效。"))
        }
        try requireActiveDevice(device)
        return (id, device, memory.flatMap(Bool.init))
    }

    private func requireIdleInstallWorker() throws {
        guard !workerBusy, !sourceLibrary.isBusy else {
            throw StoreHTTPError(status: 409, message: L10n.tr("Mac 正在处理应用任务，请稍后重试。"))
        }
    }

    func handle(_ request: StoreHTTPRequest) async -> StoreHTTPResponse {
        do {
            try authenticate(request)
            if request.isIPAUpload {
                let target = try uploadTarget(request)
                guard let upload = request.upload else {
                    throw StoreHTTPError(status: 400, message: L10n.tr("请求内容不完整。"))
                }
                let filename = request.headers["x-ipa-filename"]?.removingPercentEncoding
                let job = try await submitUploadedIPA(upload, requestID: target.requestID, deviceUDID: target.deviceUDID,
                                                      filename: filename, increasedMemoryLimit: target.increasedMemoryLimit)
                return try .json(job, status: 202)
            }
            if request.method == "GET", request.path == "/v1/status" {
                return try .json(await snapshot())
            }
            if request.method == "POST", request.path == "/v1/updates/check" {
                guard !isBusy, !sourceLibrary.isBusy else { return .error(409, L10n.tr("Mac 正在处理应用任务，请稍后检查更新。")) }
                await sourceLibrary.refreshSources()
                return try .json(await snapshot())
            }
            if request.method == "POST", request.path == "/v1/updates" {
                guard request.headers["content-type"]?.lowercased().hasPrefix("application/json") == true else {
                    return .error(415, L10n.tr("请使用 JSON 请求。"))
                }
                let input = try StoreJSON.decoder().decode(RefreshRequest.self, from: request.body)
                return try .json(await submitUpdates(input), status: 202)
            }
            if request.method == "GET", request.path == "/v1/sources" {
                return try .json(sourceLibrary.sources)
            }
            if request.method == "POST", ["/v1/sources", "/v1/sources/refresh", "/v1/sources/remove", "/v1/install"].contains(request.path) {
                guard request.headers["content-type"]?.lowercased().hasPrefix("application/json") == true else {
                    return .error(415, L10n.tr("请使用 JSON 请求。"))
                }
                if request.path == "/v1/install" {
                    let input = try StoreJSON.decoder().decode(StoreInstallRequest.self, from: request.body)
                    return try .json(await submitInstall(input), status: 202)
                }
                guard !isBusy, !sourceLibrary.isBusy else { return .error(409, L10n.tr("Mac 正在处理应用任务，请稍后重试。")) }
                let input = try StoreJSON.decoder().decode(StoreSourceRequest.self, from: request.body)
                if request.path == "/v1/sources/remove" { try sourceLibrary.removeSource(input.url) }
                else { _ = try await sourceLibrary.fetchAndSaveSource(input.url) }
                return try .json(sourceLibrary.sources)
            }
            if request.method == "POST", request.path == "/v1/refresh" {
                guard request.headers["content-type"]?.lowercased().hasPrefix("application/json") == true else {
                    return .error(415, L10n.tr("请使用 JSON 请求。"))
                }
                let input = try StoreJSON.decoder().decode(RefreshRequest.self, from: request.body)
                return try .json(submit(input), status: 202)
            }
            if request.method == "GET", request.path.hasPrefix("/v1/jobs/") {
                let id = String(request.path.dropFirst("/v1/jobs/".count))
                guard let job = jobs.first(where: { $0.id == id }) else { return .error(404, L10n.tr("任务不存在或已被清理。")) }
                return try .json(job)
            }
            return .error(404, L10n.tr("接口不存在。"))
        } catch let error as StoreHTTPError { return .error(error.status, error.message) }
        catch let error as AppSourceError { return .error(400, error.localizedDescription) }
        catch is DecodingError { return .error(400, L10n.tr("请求内容不完整。")) }
        catch { return .error(500, error.localizedDescription) }
    }

    func submit(_ input: RefreshRequest) throws -> RefreshJob {
        try requireActiveDevice(input.deviceUDID)
        let plan = try StoreJobPlanner.plan(input, records: recordsProvider(), jobs: jobs, isBusy: isBusy)
        if plan.isExisting { return plan.job }
        let job = plan.job
        let previous = jobs
        jobs.insert(job, at: 0)
        jobs = Array(jobs.prefix(30))
        do { try persistJobs() } catch { jobs = previous; throw error }
        workerBusy = true
        worker = Task { [self] in
            // Deliver and persist the job ID on the phone before installing the client itself.
            try? await Task.sleep(for: .seconds(2))
            await execute(jobID: job.id, records: plan.records)
            workerBusy = false
            worker = nil
        }
        return job
    }

    func submitInstall(_ input: StoreInstallRequest) async throws -> RefreshJob {
        try requireActiveDevice(input.deviceUDID)
        if let existing = try StoreJobPlanner.existingInstall(input, jobs: jobs) { return existing }
        guard !sourceLibrary.isBusy else { throw StoreHTTPError(status: 409, message: L10n.tr("Mac 正在更新源或下载，请稍后重试。")) }
        let available = try await devicesProvider()
        try requireActiveDevice(input.deviceUDID)
        let job = try StoreJobPlanner.planInstall(input, sources: sourceLibrary.sources, devices: available, jobs: jobs, isBusy: isBusy)
        // Device discovery yields; a concurrent request may have persisted this request in the meantime.
        if jobs.contains(where: { $0.id == job.id }) { return job }
        return try enqueueInstall(job, startingMessage: L10n.tr("正在检查源中的最新版本…")) { [self] progress in
            let source = try await sourceLibrary.fetchAndSaveSource(input.sourceURL)
            guard let version = source.catalog.apps.first(where: { $0.id == input.bundleIdentifier })?.latestVersion else {
                throw AppSourceError.invalid(L10n.tr("源中已没有这个应用的可下载版本，请刷新列表。"))
            }
            try requireActiveDevice(input.deviceUDID)
            let expiration: Date
            if let installExecutor { expiration = try await installExecutor(input, version, progress) }
            else { expiration = try await StoreInstallService.install(input, version: version, preferences: preferences, statusChanged: progress) }
            return (L10n.tr("已安装 \(version.displayVersion)，可在“我的应用”续签"), expiration)
        }
    }

    private func submitUploadedIPA(_ upload: StoreIPAUpload, requestID: String, deviceUDID: String,
                                   filename: String?, increasedMemoryLimit: Bool?) async throws -> RefreshJob {
        let contents = StoreUploadedIPA(sha256: upload.sha256, increasedMemoryLimit: increasedMemoryLimit)
        func existingJob() throws -> RefreshJob? {
            guard let job = jobs.first(where: { $0.requestID == requestID }) else { return nil }
            guard job.deviceUDID == deviceUDID, job.uploadedIPA == contents else {
                throw StoreHTTPError(status: 409, message: L10n.tr("请求编号已用于其他任务。"))
            }
            return job
        }
        if let job = try existingJob() { return job }
        try requireIdleInstallWorker()
        let available = try await devicesProvider()
        try requireActiveDevice(deviceUDID)
        if let job = try existingJob() { return job }
        try requireIdleInstallWorker()
        guard available.contains(where: { $0.udid == deviceUDID && $0.isPaired && $0.isReadyForInstallation }) else {
            throw StoreHTTPError(status: 400, message: L10n.tr("所选设备未配对或尚未就绪。"))
        }
        // The client-supplied name is a display label only. Disk paths are generated by the receiver.
        let name = filename.flatMap { value -> String? in
            guard !value.isEmpty, value.utf8.count <= 255, !value.contains("/"),
                  value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            return value
        } ?? L10n.tr("本地 IPA")
        let item = RefreshItem(id: requestID, name: name, state: .queued, message: L10n.tr("等待安装"))
        let job = RefreshJob(id: UUID().uuidString, requestID: requestID, deviceUDID: deviceUDID,
            state: .queued, items: [item], createdAt: Date(), updatedAt: Date(), uploadedIPA: contents)
        return try enqueueInstall(job, startingMessage: L10n.tr("正在解包并检查 IPA…")) { [self] progress in
            defer { withExtendedLifetime(upload) {} }
            let expiration = try await uploadedIPAInstaller(upload.fileURL, deviceUDID, preferences,
                                                            .init(increasedMemoryLimit: increasedMemoryLimit)) { message in
                progress(message, nil)
            }
            return (L10n.tr("已安装，可在“我的应用”续签"), expiration)
        }
    }

    private func enqueueInstall(_ job: RefreshJob, startingMessage: String,
                                install: @escaping @MainActor (@escaping ProgressHandler) async throws -> (String, Date)) throws -> RefreshJob {
        let previous = jobs
        jobs.insert(job, at: 0)
        jobs = Array(jobs.prefix(30))
        do { try persistJobs() } catch { jobs = previous; throw error }
        workerBusy = true
        worker = Task { [self] in
            // Allow the phone to record the response before a Store self-install can close it.
            try? await Task.sleep(for: .seconds(2))
            do {
                try requireActiveDevice(job.deviceUDID)
                try update(job.id, index: 0, state: .running, message: startingMessage)
                let (message, expiration) = try await install { [weak self] message, download in
                    self?.updateProgress(job.id, index: 0, message: message, download: download)
                }
                try update(job.id, index: 0, state: .completed, message: message, expiration: expiration)
            } catch {
                do { try update(job.id, index: 0, state: .failed, message: error.localizedDescription) }
                catch { abortJob(job.id, message: L10n.tr("任务记录写入失败：\(error.localizedDescription)")) }
            }
            lastDeviceCheck = .distantPast
            workerBusy = false
            worker = nil
        }
        return job
    }

    func submitUpdates(_ input: RefreshRequest) async throws -> RefreshJob {
        try requireActiveDevice(input.deviceUDID)
        if let existing = try StoreJobPlanner.existingUpdate(input, jobs: jobs) { return existing }
        guard !isBusy, !sourceLibrary.isBusy else { throw StoreHTTPError(status: 409, message: L10n.tr("Mac 正在处理应用任务，请稍后重试。")) }
        // Reserve the worker before device discovery or legacy IPA inspection can yield.
        workerBusy = true
        do {
            let available = try await devicesProvider()
            try requireActiveDevice(input.deviceUDID)
            guard available.contains(where: { $0.udid == input.deviceUDID && $0.isPaired && $0.isReadyForInstallation }) else {
                throw StoreHTTPError(status: 400, message: L10n.tr("所选设备未配对或尚未就绪。"))
            }
            let records = try recordsProvider()
            let updates = await StoreUpdateDetector.updates(records: records, sources: sourceLibrary.sources)
            let plan = try StoreJobPlanner.planUpdates(input, records: records, updates: updates, jobs: jobs, isBusy: false)
            let previous = jobs
            jobs.insert(plan.job, at: 0)
            jobs = Array(jobs.prefix(30))
            do { try persistJobs() } catch { jobs = previous; throw error }
            worker = Task { [self] in
                try? await Task.sleep(for: .seconds(2))
                await executeUpdates(jobID: plan.job.id, records: plan.records, updates: updates)
                workerBusy = false
                worker = nil
            }
            return plan.job
        } catch { workerBusy = false; throw error }
    }

    private func executeUpdates(jobID: String, records: [StoreRecord], updates: [StoreAppUpdate]) async {
        for (index, planned) in records.enumerated() {
            do {
                try requireActiveDevice(planned.app.deviceUDID)
                guard let record = try recordsProvider().first(where: { $0.app.id == planned.app.id }),
                      let target = updates.first(where: { $0.id == record.app.id }),
                      sourceLibrary.sources.contains(where: { $0.id == target.sourceURL }) else {
                    throw AutoSignError.command(L10n.tr("应用记录或源已变更，请重新检查更新。"))
                }
                try update(jobID, index: index, state: .running, message: L10n.tr("正在检查源中的最新版本…"))
                let source = try await sourceLibrary.fetchAndSaveSource(target.sourceURL)
                guard let version = source.catalog.apps.first(where: { $0.id == target.bundleIdentifier })?.latestVersion else {
                    throw AppSourceError.invalid(L10n.tr("源中已没有这个应用的可下载版本。"))
                }
                var installed = record.app
                if installed.buildVersion == nil { installed.buildVersion = target.installedBuildVersion }
                guard StoreUpdateDetector.isNewer(version, than: installed) else {
                    try update(jobID, index: index, state: .completed, message: L10n.tr("已是最新版本，无需更新"), expiration: record.app.expiration)
                    continue
                }
                guard let requestID = jobs.first(where: { $0.id == jobID })?.requestID else {
                    throw AutoSignError.command(L10n.tr("更新任务记录丢失。"))
                }
                let input = StoreInstallRequest(requestID: requestID,
                    deviceUDID: record.app.deviceUDID, sourceURL: target.sourceURL, bundleIdentifier: target.bundleIdentifier)
                let progress: ProgressHandler = { [weak self] message, download in
                    self?.updateProgress(jobID, index: index, message: message, download: download)
                }
                let expiration: Date
                try requireActiveDevice(input.deviceUDID)
                if let installExecutor { expiration = try await installExecutor(input, version, progress) }
                else { expiration = try await StoreInstallService.install(input, version: version, preferences: preferences, updating: record, statusChanged: progress) }
                try update(jobID, index: index, state: .completed, message: L10n.tr("已更新至 \(version.displayVersion)"), expiration: expiration)
            } catch {
                do { try update(jobID, index: index, state: .failed, message: error.localizedDescription) }
                catch { abortJob(jobID, message: L10n.tr("任务记录写入失败：\(error.localizedDescription)")); return }
            }
        }
        lastDeviceCheck = .distantPast
    }

    private func execute(jobID: String, records: [StoreRecord]) async {
        for (index, record) in records.enumerated() {
            do {
                try update(jobID, index: index, state: .running, message: L10n.tr("正在连接设备…"))
                let available = try await devicesProvider()
                try requireActiveDevice(record.app.deviceUDID)
                guard let device = available.first(where: { $0.udid == record.app.deviceUDID && $0.isReadyForInstallation }) else {
                    throw AutoSignError.command(L10n.tr("设备不可用。请解锁设备，检查 Wi-Fi、USB 配对及开发者模式。"))
                }
                let result = try await AppRefreshService.refresh(record, on: device,
                    verification: .load(from: preferences)) {
                    [weak self] message in self?.updateProgress(jobID, index: index, message: message)
                }
                try update(jobID, index: index, state: .completed,
                    message: result.message, expiration: result.expiration)
            } catch {
                do { try update(jobID, index: index, state: .failed, message: error.localizedDescription) }
                catch {
                    abortJob(jobID, message: L10n.tr("任务记录写入失败：\(error.localizedDescription)"))
                    return
                }
            }
        }
        lastDeviceCheck = .distantPast
    }

    private func requireActiveDevice(_ udid: String) throws {
        guard !DeviceRemovalStore.removedUDIDs(from: preferences).contains(udid) else {
            throw StoreHTTPError(status: 400, message: L10n.tr("此设备已移除，请先在 Mac 的设备管理中恢复。"))
        }
    }

    private func updateProgress(_ jobID: String, index: Int, message: String, download: SourceDownloadProgress? = nil) {
        do { try update(jobID, index: index, state: .running, message: message, download: download) }
        catch { status = L10n.tr("进度写入失败：\(error.localizedDescription)") }
    }

    private func abortJob(_ id: String, message: String) {
        status = message
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].state = .failed
        jobs[index].updatedAt = Date()
        for item in jobs[index].items.indices where !jobs[index].items[item].state.isTerminal {
            jobs[index].items[item].state = .failed
            jobs[index].items[item].message = message
            jobs[index].items[item].downloadProgress = nil
        }
        try? persistJobs()
    }

    private func update(_ id: String, index: Int, state: RefreshState, message: String,
                        download: SourceDownloadProgress? = nil, expiration: Date? = nil) throws {
        guard let job = jobs.firstIndex(where: { $0.id == id }) else { throw AutoSignError.command(L10n.tr("任务记录丢失。")) }
        // Persist phase changes for recovery. Polling clients read intermediate bytes from memory.
        let checkpoint = download == nil || jobs[job].items[index].downloadProgress == nil
        jobs[job].items[index].state = state
        jobs[job].items[index].message = message
        jobs[job].items[index].downloadProgress = download
        jobs[job].items[index].expiration = expiration
        let complete = jobs[job].items.allSatisfy { $0.state.isTerminal }
        jobs[job].state = complete ? (jobs[job].items.contains { $0.state == .failed } ? .failed : .completed) : .running
        jobs[job].updatedAt = Date()
        if checkpoint { try persistJobs() }
    }

    private func persistJobs() throws {
        try StoreJSON.encoder().encode(jobs).write(to: jobFile(), options: .atomic)
    }

    private func jobFile() throws -> URL {
        try (jobsDirectory ?? StoreLibrary.directory()).appendingPathComponent("jobs.json")
    }
}
