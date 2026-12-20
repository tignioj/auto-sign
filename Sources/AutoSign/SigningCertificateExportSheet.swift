import AppKit
import AutoSignLocalization
import SwiftUI
import UniformTypeIdentifiers

struct SigningCertificateExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    let devices: [AppleDevice]
    let selectedDeviceUDID: String?

    private enum Selection: Hashable {
        case none
        case installation(String)
        case identity(String)
    }

    @State private var options: SigningCertificateOptions?
    @State private var selection = Selection.none
    @State private var password = ""
    @State private var confirmation = ""
    @State private var errorMessage: String?
    @State private var exporting = false
    @State private var savedFile: URL?

    private var installation: SigningCertificateOptions.Installation? {
        guard case .installation(let id) = selection else { return nil }
        return options?.installations.first { $0.id == id }
    }

    private var selectedIdentity: SigningIdentity? {
        if let installation { return options?.identity(for: installation) }
        guard case .identity(let id) = selection else { return nil }
        return options?.identities.first { $0.id == id }
    }

    private var passwordValid: Bool {
        SigningCertificateExport.validPassword(password) && password.utf8.elementsEqual(confirmation.utf8)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(L10n.tr("导出签名证书"), systemImage: "key.fill").font(.title2.weight(.semibold))
            if let savedFile {
                completion(for: savedFile)
            } else {
                if let options {
                    certificatePicker(options)
                    passwordFields.disabled(selectedIdentity == nil)
                    Label(L10n.tr("文件包含签名私钥。请使用独立的强密码，只传给自己的设备，导入后删除多余副本。"),
                          systemImage: "lock.shield")
                        .font(.callout).foregroundStyle(.secondary)
                } else if errorMessage == nil {
                    ProgressView().controlSize(.small)
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.orange).textSelection(.enabled)
                }
                HStack {
                    if exporting { ProgressView().controlSize(.small) }
                    Spacer()
                    Button(L10n.tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(L10n.tr("保存 .p12…")) { chooseDestination() }
                        .keyboardShortcut(.defaultAction).disabled(selectedIdentity == nil || !passwordValid)
                }
                .disabled(exporting)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(26).frame(width: 550)
        .disabled(exporting)
        .interactiveDismissDisabled(exporting)
        .task { await loadOptions() }
        .onDisappear { clearPasswords() }
    }

    @ViewBuilder
    private func certificatePicker(_ options: SigningCertificateOptions) -> some View {
        Text(L10n.tr("导入 S2Arm 时，选择对应设备上的 S2Arm 安装记录，即可匹配原签名证书。"))
            .font(.callout).foregroundStyle(.secondary)
        Picker(L10n.tr("签名证书"), selection: $selection) {
            Text(L10n.tr("选择安装记录或本机证书")).tag(Selection.none)
            if !options.installations.isEmpty {
                Section(L10n.tr("安装记录")) {
                    ForEach(options.installations) { item in
                        Text(item.title).tag(Selection.installation(item.id))
                    }
                }
            }
            Section(L10n.tr("本机证书")) {
                ForEach(options.identities) { item in
                    Text("\(item.name) · \(item.hash.prefix(10))").tag(Selection.identity(item.id))
                }
            }
        }
        .onChange(of: selection) { errorMessage = nil }
        if let identity = selectedIdentity {
            VStack(alignment: .leading, spacing: 5) {
                Text(identity.name).fontWeight(.medium)
                Text("SHA-1  \(identity.hash)").font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            }
            .textSelection(.enabled)
        } else if installation != nil {
            Text(L10n.tr("本机没有这次安装使用的有效证书和私钥。请在原签名 Mac 上导出，或检查钥匙串后重新打开此窗口。"))
                .foregroundStyle(.orange)
        } else if options.identities.isEmpty {
            Text(L10n.tr("未找到有效的签名证书和私钥。请先用 AutoSign 安装应用，或检查本机钥匙串。"))
                .foregroundStyle(.orange)
        }
    }

    private var passwordFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            SecureField(L10n.tr("导出密码（至少 8 位）"), text: $password)
            SecureField(L10n.tr("再次输入导出密码"), text: $confirmation)
            if !password.isEmpty && !SigningCertificateExport.validPassword(password) {
                Text(L10n.tr("请设置至少 8 位的导出密码，不能全为空格。")).font(.caption).foregroundStyle(.orange)
            } else if !confirmation.isEmpty && !passwordValid {
                Text(L10n.tr("两次输入的密码不一致。")).font(.caption).foregroundStyle(.orange)
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    @ViewBuilder
    private func completion(for url: URL) -> some View {
        Label(url.lastPathComponent, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        Text(L10n.tr("将 .p12 传到自己的设备。在 S2Arm 打开齿轮 → 签名证书 → 导入 .p12，选择文件并输入刚设置的密码。"))
        HStack {
            Button(L10n.tr("在 Finder 中显示")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Spacer()
            Button(L10n.tr("完成")) { dismiss() }.keyboardShortcut(.defaultAction)
        }
    }

    private func loadOptions() async {
        do {
            let identities = try await SigningService.identities()
            let records = try await Task.detached {
                let removed = DeviceRemovalStore.removedUDIDs()
                return try StoreLibrary.records().filter { !removed.contains($0.app.deviceUDID) }
            }.value
            let choices = SigningCertificateOptions(records: records, devices: devices, identities: identities)
            options = choices
            if let suggested = choices.suggestedInstallation(on: selectedDeviceUDID) {
                selection = .installation(suggested.id)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func chooseDestination() {
        guard !exporting, let identity = selectedIdentity, passwordValid else { return }
        let panel = NSSavePanel()
        panel.title = L10n.tr("导出签名证书")
        panel.allowedContentTypes = [.pkcs12]
        panel.canCreateDirectories = true
        let prefix = installation?.isS2Arm == true ? "S2Arm" : "AutoSign"
        panel.nameFieldStringValue = "\(prefix)-\(identity.hash.prefix(10)).p12"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        errorMessage = nil
        exporting = true
        let passphrase = password
        clearPasswords()
        Task {
            defer { exporting = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try SigningCertificateExport.export(fingerprint: identity.hash, password: passphrase, to: url)
                }.value
                savedFile = url
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func clearPasswords() {
        password = ""
        confirmation = ""
    }
}
