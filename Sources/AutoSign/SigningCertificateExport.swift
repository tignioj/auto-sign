import AutoSignLocalization
import Darwin
import Foundation
import Security

enum SigningCertificateExport {
    static func validPassword(_ password: String) -> Bool {
        password.count >= 8 && !password.utf8.contains(0)
            && !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func export(fingerprint: String, password: String, to destination: URL,
                       searchList: [SecKeychain]? = nil) throws {
        var query: [CFString: Any] = [
            kSecClass: kSecClassIdentity,
            kSecReturnRef: true,
            kSecMatchLimit: kSecMatchLimitAll
        ]
        if let searchList { query[kSecMatchSearchList] = searchList }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw keychainError(status) }
        let identity = try matchingIdentity(fingerprint: fingerprint, in: result as? [SecIdentity] ?? [])
        try save(pkcs12(identity: identity, password: password), to: destination)
    }

    // Use the exact certificate recorded at installation, even if two identities have the same name.
    static func matchingIdentity(fingerprint: String, in identities: [SecIdentity]) throws -> SecIdentity {
        let expected = fingerprint.uppercased()
        for identity in identities {
            var certificate: SecCertificate?
            guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate else { continue }
            let der = SecCertificateCopyData(certificate) as Data
            if IndependentProvisioningService.certificateHash(der) == expected { return identity }
        }
        throw AutoSignError.command(L10n.tr("在本机钥匙串中找不到匹配的证书和私钥。请在原签名 Mac 上导出。"))
    }

    static func pkcs12(identity: SecIdentity, password: String) throws -> Data {
        guard validPassword(password) else {
            throw AutoSignError.command(L10n.tr("请设置至少 8 位的导出密码，不能全为空格。"))
        }
        let passphrase = password as CFString
        var parameters = SecItemImportExportKeyParameters()
        parameters.version = UInt32(SEC_KEY_IMPORT_EXPORT_PARAMS_VERSION)
        parameters.passphrase = .passUnretained(passphrase)
        var exported: CFData?
        let status = withExtendedLifetime(passphrase) {
            SecItemExport(identity, .formatPKCS12, [], &parameters, &exported)
        }
        guard status == errSecSuccess, let exported, CFDataGetLength(exported) > 0 else {
            throw keychainError(status)
        }
        return exported as Data
    }

    // Keep the file private from creation and replace a confirmed destination only after a full write.
    static func save(_ data: Data, to destination: URL) throws {
        guard destination.isFileURL, destination.pathExtension.lowercased() == "p12", !data.isEmpty else {
            throw AutoSignError.command(L10n.tr("请选择扩展名为 .p12 的本地文件。"))
        }
        var path = Array(destination.deletingLastPathComponent().appendingPathComponent(".AutoSign-XXXXXX").path.utf8CString)
        let descriptor = mkstemp(&path)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try file.write(contentsOf: data)
            try file.close()
            guard rename(path, destination.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            unlink(path)
            throw error
        }
    }

    private static func keychainError(_ status: OSStatus) -> AutoSignError {
        switch status {
        case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed:
            return .command(L10n.tr("未获得私钥访问权限。请解锁钥匙串，在系统提示时允许导出。"))
        default:
            return .command(L10n.tr("无法导出签名证书。请确认私钥允许导出（钥匙串错误 \(status)）。"))
        }
    }
}

/// Installation records and local identities are separate choices. A missing installation
/// identity must never silently fall back to a different certificate from the same team.
struct SigningCertificateOptions {
    struct Installation: Identifiable {
        let id: String
        let title: String
        let deviceUDID: String
        let fingerprint: String
        let isS2Arm: Bool
    }

    let installations: [Installation]
    let identities: [SigningIdentity]

    init(records: [StoreRecord], devices: [AppleDevice], identities: [SigningIdentity]) {
        var seen = Set<String>()
        self.identities = identities.filter { seen.insert($0.hash.uppercased()).inserted }
        installations = records.map { record in
            let app = record.app
            let name = devices.first { $0.udid == app.deviceUDID }?.name ?? "…\(app.deviceUDID.suffix(8))"
            let title = [app.name, name, record.teamIdentifier].compactMap { $0 }.joined(separator: " · ")
            let bundleID = (record.sourceBundleIdentifier ?? app.bundleIdentifier).lowercased()
            return Installation(id: app.id, title: title, deviceUDID: app.deviceUDID,
                                fingerprint: record.identityID.uppercased(),
                                isS2Arm: bundleID == "io.s2arm.games" || bundleID.hasPrefix("io.s2arm.games.autosign."))
        }.sorted {
            if $0.isS2Arm != $1.isS2Arm { return $0.isS2Arm }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    func suggestedInstallation(on deviceUDID: String?) -> Installation? {
        let candidates = installations.filter(\.isS2Arm)
        if candidates.count == 1 { return candidates.first }
        let selected = candidates.filter { $0.deviceUDID == deviceUDID }
        return selected.count == 1 ? selected.first : nil
    }

    func identity(for installation: Installation) -> SigningIdentity? {
        identities.first { $0.hash.uppercased() == installation.fingerprint }
    }
}
