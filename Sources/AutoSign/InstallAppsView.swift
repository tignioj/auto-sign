import AutoSignLocalization
import SwiftUI
import UniformTypeIdentifiers

struct InstallAppsView: View {
    @Environment(\.locale) private var locale
    @ObservedObject var model: AppModel
    @ObservedObject private var independentAccount = IndependentAccountModel.shared
    @ObservedObject private var storeServer = StoreServer.shared
    @ObservedObject var sourceLibrary: SourceLibraryModel
    @Binding var searchText: String
    @Binding var useLocalIPA: Bool
    @Binding var localIPA: URL?
    let onManageDevices: () -> Void
    let onManageSources: () -> Void
    let onSigningSettings: () -> Void

    var body: some View {
        // Recompute String-based translations when the app language changes.
        let _ = locale
        VStack(spacing: 20) {
            installationContext
            Picker(L10n.tr("安装方式"), selection: $useLocalIPA) {
                Text(L10n.tr("应用源")).tag(false)
                Text(L10n.tr("本地 IPA")).tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 320)
            .frame(maxWidth: .infinity, alignment: .leading)
            .disabled(model.stage.isRunning)
            if useLocalIPA { localIPASection } else { appsSection }
            if !useLocalIPA || !model.operationItems.isEmpty { actionBar }
        }
    }

    private var localIPASection: some View {
        AppCard(title: L10n.tr("本地 IPA"), symbol: "doc") {
            HStack(spacing: 12) {
                Button(L10n.tr("选择 IPA…")) {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [UTType(filenameExtension: "ipa") ?? .data]
                    panel.canChooseDirectories = false
                    panel.allowsMultipleSelection = false
                    if panel.runModal() == .OK, let url = panel.url { localIPA = url }
                }
                .disabled(model.stage.isRunning)
                Text(localIPA?.lastPathComponent ?? L10n.tr("尚未选择 IPA"))
                    .lineLimit(1).truncationMode(.middle).help(localIPA?.path ?? "")
                Spacer()
                Button {
                    if let localIPA { model.installLocalIPA(at: localIPA) }
                } label: {
                    Label(L10n.tr("安装 IPA"), systemImage: "arrow.down.app.fill")
                }
                .buttonStyle(.borderedProminent).tint(.cyan)
                .disabled(localIPA == nil || !model.canInstallLocalIPA || independentAccount.isBusy || storeServer.isBusy)
            }
            if model.selectedDevice?.isReadyForInstallation != true {
                Text(L10n.tr("请选择已就绪的目标设备。")).font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private var installationContext: some View {
        AppCard(title: L10n.tr("安装目标"), symbol: "arrow.down.app") {
            HStack(spacing: 12) {
                Image(systemName: model.selectedDevice?.kind.symbol ?? "ipad.and.iphone")
                    .font(.title2).foregroundStyle(.cyan).frame(width: 30)
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.selectedDevice?.name ?? L10n.tr("尚未选择设备")).font(.headline)
                    Text(model.selectedDevice?.statusText ?? L10n.tr("前往设备管理连接或配对设备"))
                        .font(.caption).foregroundStyle(model.selectedDevice?.isReadyForInstallation == true ? Color.secondary : .orange)
                }
                Spacer()
                Menu(model.selectedDevice == nil ? L10n.tr("选择设备") : L10n.tr("切换设备")) {
                    ForEach(DeviceKind.allCases) { kind in
                        Section(kind.title) {
                            ForEach(model.devices.filter { $0.kind == kind }) { device in
                                Button { model.selectDevice(device) } label: {
                                    if model.selectedDeviceID == device.id {
                                        Label(device.name, systemImage: "checkmark")
                                    } else {
                                        Text(device.name)
                                    }
                                }
                            }
                        }
                    }
                    Divider()
                    Button(L10n.tr("设备管理…"), action: onManageDevices)
                }
                .fixedSize().disabled(model.isBusy)
            }
            Divider().opacity(0.35)
            HStack(spacing: 12) {
                Image(systemName: "signature").foregroundStyle(.cyan).frame(width: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.tr("新应用使用的账号")).font(.callout.weight(.medium))
                    Text(model.newInstallSigningDescription)
                        .font(.caption).foregroundStyle(needsSigningSetup ? Color.orange : .secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Button(L10n.tr("签名设置"), action: onSigningSettings)
            }
        }
    }

    private var appsSection: some View {
        AppCard(title: L10n.tr("选择应用"), symbol: "square.stack.3d.up") {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label(L10n.tr("已选 \(model.selectedApps.count) 个应用"), systemImage: "checkmark.circle")
                        .font(.callout.weight(.medium))
                    Spacer()
                    if !model.selectedApps.isEmpty {
                        Button(L10n.tr("清空选择")) { model.clearAppSelection() }.disabled(model.isBusy)
                    }
                }
                if model.selectedDevice == nil {
                    Text(L10n.tr("请先选择目标设备，再勾选应用。"))
                        .font(.callout).foregroundStyle(.orange)
                }
                SourceLibraryView(library: sourceLibrary, model: model, searchText: $searchText, onManageSources: onManageSources)
                if !model.selectedApps.isEmpty {
                    Divider()
                    Text(L10n.tr("本次操作的应用"))
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(model.selectedApps) { selection in
                        HStack {
                            Text(selection.app.name).font(.callout)
                            Text(sourceLibrary.sources.first { $0.id == selection.sourceURL }?.catalog.name ?? L10n.tr("源已移除"))
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button { model.removeSelectedApp(selection.id) } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.tr("取消选择 ") + selection.app.name)
                            .disabled(model.isBusy)
                        }
                    }
                }
            }
        }
    }

    private var actionBar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: statusIcon).foregroundStyle(statusColor)
                Text(L10n.stored(model.detail)).font(.callout)
                    .foregroundStyle(model.stage.isRunning ? .primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
            }
            if !useLocalIPA { sourceActions }
            operationResults
        }
        .padding(18).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder private var sourceActions: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.selectedDevice.map { L10n.tr("目标：") + $0.name } ?? L10n.tr("尚未选择设备"))
                    .font(.callout.weight(.semibold))
                Text(L10n.tr("已选 \(model.selectedApps.count) 个应用"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { model.perform(.refresh) } label: {
                Label(L10n.tr("续签所选应用"), systemImage: "arrow.clockwise")
                    .frame(minWidth: 120).padding(.vertical, 4)
            }
            .buttonStyle(.bordered).disabled(!model.canRefreshApps || independentAccount.isBusy)
            Button { model.perform(.install) } label: {
                Label(L10n.tr("安装所选应用"), systemImage: "arrow.down.app.fill")
                    .frame(minWidth: 120).padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent).tint(.cyan).disabled(!model.canInstall || independentAccount.isBusy)
        }
        if model.selectedDevice != nil {
            Toggle(L10n.tr("此设备仅更新描述文件，禁止覆盖安装"), isOn: Binding(
                get: { model.profileOnlyRefresh }, set: { model.setProfileOnlyRefresh($0) }))
                .toggleStyle(.checkbox).disabled(model.isBusy)
            if model.profileOnlyRefresh {
                Text(L10n.tr("适用于此设备的手动、手机及后台续签；连接失败或签名不兼容时会停止，不会重装应用。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if !model.selectedApps.isEmpty && !model.stage.isRunning {
            if needsSigningSetup && model.selectedApps.contains(where: { model.managedApps[$0.id] == nil }) {
                Text(L10n.tr("首次安装前，请在签名设置中选择账号和团队。"))
                    .font(.caption).foregroundStyle(.orange)
            }
            let missing = model.selectedApps.filter { model.managedApps[$0.id] == nil }.count
            if missing > 0 {
                Text(L10n.tr("所选应用中有 \(missing) 个尚未在此设备安装；请先安装，或取消勾选这些应用后续签。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        Text(L10n.tr("安装会获取源中的最新版本；续签使用这台设备已保存的版本。每个应用独立处理，结果显示在下方。"))
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private var operationResults: some View {
        if !model.operationItems.isEmpty {
            Divider()
            ForEach(model.operationItems) { item in
                HStack(alignment: .top, spacing: 10) {
                    if item.downloadProgress != nil && item.state == .running {
                        Image(systemName: "arrow.down.circle").foregroundStyle(.cyan).frame(width: 18)
                    } else if item.state == .running {
                        ProgressView().controlSize(.small).frame(width: 18)
                    } else {
                        Image(systemName: item.state == .completed ? "checkmark.circle.fill"
                            : item.state == .failed ? "exclamationmark.circle.fill" : "clock")
                            .foregroundStyle(item.state == .completed ? Color.green
                                : item.state == .failed ? Color.orange : Color.secondary)
                            .frame(width: 18)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name).font(.callout.weight(.medium))
                        Text(L10n.stored(item.message)).font(.caption).foregroundStyle(item.state == .failed ? .orange : .secondary)
                            .monospacedDigit().textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        if item.state == .running, let download = item.downloadProgress {
                            ProgressView(value: download.fractionCompleted)
                                .progressViewStyle(.linear)
                                .accessibilityHidden(true)
                        }
                        if let expiration = item.expiration {
                            Text(L10n.tr("签名到期：") + displayDate(expiration)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
            }
        }
    }

    private var needsSigningSetup: Bool {
        !model.hasNewInstallSigningConfiguration
    }

    private var statusIcon: String {
        switch model.stage {
        case .failed: "xmark.octagon.fill"
        case .finished: "checkmark.circle.fill"
        case .idle: "info.circle"
        default: "gearshape.2.fill"
        }
    }

    private var statusColor: Color {
        switch model.stage {
        case .failed: model.completedAppCount == 0 ? .red : .orange
        case .finished: .green
        default: .cyan
        }
    }

}
