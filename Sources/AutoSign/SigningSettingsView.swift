import AutoSignLocalization
import SwiftUI

struct SigningSettingsView: View {
    @Environment(\.locale) private var locale
    @AppStorage(AppLanguage.preferenceKey) private var language = AppLanguage.system.rawValue
    @ObservedObject var model: AppModel
    @ObservedObject var independentAccount: IndependentAccountModel
    @State private var accountEditor: AccountEditor?
    @State private var labelEditor: SigningAccountChoice?
    @State private var showCertificateExport = false
    @State private var showAdvanced = false
    @State private var showAlternativeXcode = false
    @State private var managementMessage: String?

    init(model: AppModel, independentAccount: IndependentAccountModel = .shared) {
        self.model = model
        self.independentAccount = independentAccount
    }

    private struct AccountEditor: Identifiable {
        let id = UUID()
        let email: String
    }

    private var isBusy: Bool { model.isBusy || independentAccount.isBusy }
    private var choices: [SigningAccountChoice] {
        SigningAccountChoice.choices(accounts: independentAccount.accounts, xcodeTeams: model.xcodeTeams,
            selectedAccountID: independentAccount.selectedAccountID,
            selectedTeamID: independentAccount.selectedTeamID,
            selectedXcodeTeamID: model.selectedXcodeTeamID, aliases: model.xcodeTeamAliases,
            includeAlternativeXcode: showAlternativeXcode)
    }
    private var usesManualProfile: Bool {
        independentAccount.selectedAccountID.isEmpty && model.selectedXcodeTeamID.isEmpty
    }

    var body: some View {
        let _ = locale
        VStack(alignment: .leading, spacing: 20) {
            accountSection
            advancedSection
            HStack(spacing: 12) {
                Label(L10n.tr("界面语言"), systemImage: "globe").foregroundStyle(.secondary)
                Spacer()
                Picker(L10n.tr("界面语言"), selection: $language) {
                    ForEach(AppLanguage.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .labelsHidden().fixedSize()
            }
            .font(.callout).padding(.horizontal, 4)
        }
        .sheet(item: $accountEditor) { editor in
            IndependentAccountView(initialEmail: editor.email, isOperationBusy: model.isBusy, account: independentAccount)
        }
        .sheet(item: $labelEditor) { choice in
            XcodeAccountLabelSheet(choice: choice) { value in
                model.setXcodeTeamAlias(value, for: choice.teamID)
            }
        }
        .sheet(isPresented: $showCertificateExport) {
            SigningCertificateExportSheet(devices: model.devices, selectedDeviceUDID: model.selectedDevice?.udid)
        }
    }

    private var accountSection: some View {
        AppCard(title: L10n.tr("新应用使用的账号"), symbol: "person.crop.circle.badge.checkmark") {
            Text(L10n.tr("点选一个账号，用于接下来新安装的应用。"))
                .font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button { accountEditor = AccountEditor(email: "") } label: {
                    Label(L10n.tr("添加 Apple 账号"), systemImage: "plus")
                }
                .buttonStyle(.borderedProminent).tint(.cyan)
                Button { Task { await model.refresh() } } label: {
                    Label(L10n.tr("刷新列表"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                if model.isRefreshing { ProgressView().controlSize(.small) }
                Spacer(minLength: 0)
            }
            .disabled(isBusy)

            if choices.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.tr("还没有可选账号")).font(.headline)
                    Text(L10n.tr("点击“添加 Apple 账号”，或先在 Xcode 登录，再刷新此列表。"))
                        .font(.callout).foregroundStyle(.secondary)
                }
                .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                .background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
            } else {
                VStack(spacing: 10) {
                    ForEach(choices) { choice in accountRow(choice) }
                }
            }

            if usesManualProfile {
                Label(model.profileURL == nil ? L10n.tr("尚未选择账号，请点选上方卡片。") : L10n.tr("当前使用手动描述文件，可点选上方账号切换。"),
                      systemImage: model.profileURL == nil ? "info.circle" : "doc.badge.gearshape")
                    .font(.callout).foregroundStyle(model.profileURL == nil ? Color.orange : .secondary)
            }
            if let error = model.xcodeTeamsError {
                Label(L10n.stored(error), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).textSelection(.enabled)
            }
            if let managementMessage {
                Text(L10n.stored(managementMessage)).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Divider().opacity(0.4)
            Label(L10n.tr("已有应用会继续使用原账号更新和续签。"), systemImage: "arrow.triangle.2.circlepath")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func accountRow(_ choice: SigningAccountChoice) -> some View {
        let native: Bool = if case .independent = choice.route { true } else { false }
        return HStack(alignment: .center, spacing: 10) {
            Button { select(choice) } label: {
                HStack(alignment: .center, spacing: 14) {
                    Image(systemName: choice.isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 23)).foregroundStyle(choice.isSelected ? Color.cyan : .secondary)
                    VStack(alignment: .leading, spacing: 7) {
                        Text(choice.title).font(.system(size: 16, weight: .semibold))
                            .lineLimit(2).multilineTextAlignment(.leading)
                        HStack(spacing: 6) {
                            if choice.title != choice.teamName {
                                Text(choice.teamName).lineLimit(1)
                                Text("·")
                            } else {
                                Text("Team ID")
                            }
                            Text(choice.teamID).fontDesign(.monospaced).fixedSize()
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        Text(native ? L10n.tr("AutoSign 登录 · 锁屏时也可续签") : L10n.tr("Xcode 登录 · 签发时需解锁 Mac"))
                            .font(.caption).foregroundStyle(.secondary)
                        if !choice.isAvailable {
                            Text(L10n.tr("团队暂不可用，请在 Xcode 检查登录后刷新。"))
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                    Spacer(minLength: 4)
                    if choice.isSelected {
                        Text(L10n.tr("当前使用")).font(.caption.weight(.semibold)).foregroundStyle(.cyan)
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(.cyan.opacity(0.12), in: Capsule())
                    }
                }
                .padding(.vertical, 16).padding(.leading, 16)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(isBusy || !choice.isAvailable)
            .accessibilityLabel(choice.title + " · " + choice.teamID)
            .accessibilityValue(choice.isSelected ? L10n.tr("当前使用") : L10n.tr("未选择"))
            .help(L10n.tr("用于新安装"))

            Menu {
                switch choice.route {
                case .independent(let accountID, _):
                    Button(L10n.tr("重新登录")) { accountEditor = AccountEditor(email: accountID) }
                    Divider()
                    Button(L10n.tr("退出此账号"), role: .destructive) {
                        independentAccount.signOut(accountID: accountID)
                        managementMessage = independentAccount.status
                    }
                case .xcode:
                    Button(choice.userLabel == nil ? L10n.tr("添加邮箱备注") : L10n.tr("编辑账号备注")) { labelEditor = choice }
                    Button(L10n.tr("在 AutoSign 登录此账号")) {
                        accountEditor = AccountEditor(email: choice.userLabel?.contains("@") == true ? choice.userLabel! : "")
                    }
                }
            } label: {
                Image(systemName: "ellipsis").font(.body.weight(.semibold)).frame(width: 28, height: 30)
            }
            .menuStyle(.borderlessButton).fixedSize().padding(.trailing, 12)
            .disabled(isBusy).help(L10n.tr("账号操作"))
        }
        .background(choice.isSelected ? Color.cyan.opacity(0.065) : Color.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(choice.isSelected ? Color.cyan.opacity(0.7) : .white.opacity(0.1), lineWidth: choice.isSelected ? 1.5 : 1))
    }

    private func select(_ choice: SigningAccountChoice) {
        guard !isBusy, choice.isAvailable else { return }
        managementMessage = nil
        switch choice.route {
        case .independent(let accountID, let teamID):
            independentAccount.selectAccount(accountID)
            if independentAccount.selectedAccountID == accountID { independentAccount.selectedTeamID = teamID }
            else { managementMessage = independentAccount.status }
        case .xcode(let teamID):
            model.selectXcodeTeam(teamID)
            independentAccount.useXcode()
            if !independentAccount.selectedAccountID.isEmpty { managementMessage = independentAccount.status }
        }
    }

    private var advancedSection: some View {
        AppCard(title: L10n.tr("更多设置"), symbol: "slider.horizontal.3") {
            HStack(spacing: 12) {
                Button { showCertificateExport = true } label: {
                    Label(L10n.tr("导出签名证书…"), systemImage: "square.and.arrow.up")
                }
                .disabled(isBusy)
                Text(L10n.tr("将证书和私钥保存为加密的 .p12 文件，供 S2Arm 等应用导入。"))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            DisclosureGroup(L10n.tr("证书与手动签名（高级）"), isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: 16) {
                    Text(L10n.tr("安装时会自动匹配证书和描述文件，通常无需修改。"))
                        .font(.caption).foregroundStyle(.secondary)
                    Picker(L10n.tr("优先使用的证书"), selection: Binding(get: { model.selectedIdentityID }, set: { model.rememberIdentity($0) })) {
                        Text(L10n.tr("自动匹配")).tag(Optional<String>.none)
                        ForEach(model.identities) { Text($0.name).tag(Optional($0.id)) }
                    }
                    Divider()
                    Text(L10n.tr("手动描述文件")).font(.subheadline.weight(.medium))
                    Text(model.profileURL?.lastPathComponent ?? L10n.tr("尚未选择描述文件"))
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    HStack {
                        Button(L10n.tr("选择文件…")) { model.chooseProfile() }
                        Button(L10n.tr("改用此描述文件")) {
                            model.selectXcodeTeam("")
                            independentAccount.useXcode()
                        }.disabled(model.profileURL == nil || usesManualProfile)
                    }
                    Divider()
                    Toggle(L10n.tr("显示同一团队的 Xcode 登录选项"), isOn: $showAlternativeXcode)
                        .toggleStyle(.checkbox)
                    Text(L10n.stored(model.accountStatus.detail)).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.top, 14).disabled(isBusy)
            }
            Text(L10n.tr("Xcode 未提供邮箱时，可在账号右侧菜单中添加邮箱备注。"))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct XcodeAccountLabelSheet: View {
    @Environment(\.dismiss) private var dismiss
    let choice: SigningAccountChoice
    let save: (String) -> Void
    @State private var label: String

    init(choice: SigningAccountChoice, save: @escaping (String) -> Void) {
        self.choice = choice
        self.save = save
        _label = State(initialValue: choice.userLabel ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(L10n.tr("编辑账号备注")).font(.title2.weight(.semibold))
            Text(choice.teamName + " · " + choice.teamID).font(.callout).foregroundStyle(.secondary)
            TextField(L10n.tr("邮箱或容易辨认的名称"), text: $label)
                .textFieldStyle(.roundedBorder).autocorrectionDisabled()
            Text(L10n.tr("备注只在此 Mac 显示，不会改变 Xcode 账号或签名团队。留空可恢复团队名称。"))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L10n.tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.tr("保存")) { save(label); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(26).frame(width: 430)
    }
}
