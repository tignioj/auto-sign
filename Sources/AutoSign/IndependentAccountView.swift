import AutoSignLocalization
import SwiftUI

/// Account management stays in a sheet; selecting a signing identity belongs to
/// the account list. Adding or reauthenticating here never changes that choice.
struct IndependentAccountView: View {
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var account: IndependentAccountModel
    let initialEmail: String
    let isOperationBusy: Bool
    @State private var email: String
    @State private var password = ""
    @State private var verificationCode = ""
    @State private var showStatus = false
    @State private var showAuthenticationSettings = false
    @State private var anisetteServer = UserDefaults.standard.string(forKey: WindowsAnisetteProvider.serverKey) ?? ""

    init(initialEmail: String = "", isOperationBusy: Bool = false, account: IndependentAccountModel = .shared) {
        self.initialEmail = initialEmail
        self.isOperationBusy = isOperationBusy
        self.account = account
        _email = State(initialValue: initialEmail)
    }

    private var isBusy: Bool { isOperationBusy || account.isBusy }
    private var isAdding: Bool {
        !account.accounts.contains { $0.id == AppleAccountStore.normalizedEmail(initialEmail) }
    }
    private var canSubmit: Bool {
        !isBusy && !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
    }
    private var validVerificationCode: Bool {
        let code = verificationCode.trimmingCharacters(in: .whitespacesAndNewlines)
        return code.count == 6 && code.allSatisfy(\.isNumber)
    }

    var body: some View {
        let _ = locale
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: isAdding ? "person.crop.circle.badge.plus" : "person.badge.key.fill")
                    .font(.system(size: 28)).foregroundStyle(.cyan)
                    .frame(width: 44, height: 44)
                    .background(.cyan.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 6) {
                    Text(isAdding ? L10n.tr("添加 Apple 账号") : L10n.tr("重新登录"))
                        .font(.title2.weight(.semibold))
                    Text(L10n.tr("在 AutoSign 登录后，此账号可用于 Mac 锁屏时续签。"))
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        credentialsForm
                        if account.needsVerification { verificationForm.id("verification") }
                        if showStatus || account.isBusy {
                            HStack(alignment: .top, spacing: 8) {
                                if account.isBusy { ProgressView().controlSize(.small) }
                                Text(L10n.stored(account.status)).font(.callout)
                                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        authenticationSettings
                        Label(L10n.tr("密码和会话保存在此 Mac 的登录钥匙串。"), systemImage: "lock.shield")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.trailing, 4)
                }
                .frame(height: account.needsVerification ? 400 : (showAuthenticationSettings ? 360 : 230))
                .onChange(of: account.needsVerification) { _, required in
                    if required { withAnimation { proxy.scrollTo("verification", anchor: .center) } }
                }
            }
            Divider()
            HStack {
                Button(L10n.tr("关闭")) { password = ""; dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(isBusy)
                Spacer()
                if !account.needsVerification {
                    Button(isAdding ? L10n.tr("登录并添加账号") : L10n.tr("重新登录"), action: signIn)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction).disabled(!canSubmit)
                }
            }
        }
        .padding(28)
        .frame(width: 540)
        .interactiveDismissDisabled(account.isBusy)
        .onDisappear { password = ""; verificationCode = "" }
    }

    private var credentialsForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("Apple 账号（电子邮件）")).font(.callout.weight(.medium))
                if isAdding {
                    TextField("name@example.com", text: $email)
                        .textContentType(.username).autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder).disabled(isBusy)
                } else {
                    Text(initialEmail).font(.body).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("Apple 账号密码")).font(.callout.weight(.medium))
                SecureField(L10n.tr("Apple 账号密码"), text: $password)
                    .textContentType(.password).textFieldStyle(.roundedBorder).disabled(isBusy)
                    .onSubmit { if canSubmit { signIn() } }
            }
            Text(L10n.tr("登录后，可在账号列表中选择用于新安装。"))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var verificationForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(L10n.tr("输入 Apple 验证码"), systemImage: "checkmark.shield")
                .font(.callout.weight(.semibold))
            Text(L10n.tr("查看受信任设备或短信中的六位验证码。"))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField(L10n.tr("六位 Apple 验证码"), text: $verificationCode)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 160)
                    .onSubmit { if validVerificationCode { submitVerification() } }
                Button(L10n.tr("验证"), action: submitVerification)
                    .buttonStyle(.borderedProminent).disabled(!validVerificationCode)
                Button(L10n.tr("取消验证")) { verificationCode = ""; account.cancelVerification() }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.cyan.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    private var authenticationSettings: some View {
        DisclosureGroup(L10n.tr("设备认证服务（高级）"), isExpanded: $showAuthenticationSettings) {
            VStack(alignment: .leading, spacing: 10) {
                Text(WindowsAnisetteProvider.configuredURL.map { L10n.tr("当前：") + ($0.host ?? $0.absoluteString) }
                    ?? L10n.tr("当前：本机设备认证"))
                    .font(.caption).foregroundStyle(.secondary)
                Text(L10n.tr("仅在登录失败或需要自托管认证服务时配置。"))
                    .font(.caption).foregroundStyle(.secondary)
                TextField(L10n.tr("自托管服务地址"), text: $anisetteServer)
                    .textFieldStyle(.roundedBorder).autocorrectionDisabled()
                    .disabled(isBusy || !account.accounts.isEmpty)
                HStack {
                    Button(L10n.tr("启用此服务")) {
                        showStatus = true
                        account.configureWindowsAnisette(anisetteServer)
                    }
                    Button(L10n.tr("使用本机认证")) {
                        showStatus = true
                        account.configureWindowsAnisette(nil)
                    }
                }
                .disabled(isBusy || !account.accounts.isEmpty)
                if !account.accounts.isEmpty {
                    Text(L10n.tr("退出所有独立账号后可更换设备认证服务。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(L10n.tr("服务会接收设备认证资料；账号密码和验证码只发送给 Apple。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.top, 10)
        }
        .font(.callout)
    }

    private func signIn() {
        let submittedPassword = password
        password = ""
        showStatus = true
        Task {
            if await account.signIn(email: email, password: submittedPassword, selectForNewInstall: false) {
                dismiss()
            }
        }
    }

    private func submitVerification() {
        account.submitVerification(verificationCode)
        verificationCode = ""
    }
}
