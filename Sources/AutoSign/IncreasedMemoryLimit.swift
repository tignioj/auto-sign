import AutoSignLocalization
import Foundation

enum IncreasedMemoryLimit {
    static let key = "com.apple.developer.kernel.increased-memory-limit"

    static func granted(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
        return number.boolValue
    }

    static func isSigned(in data: Data) -> Bool {
        let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        return granted(values?[key])
    }

    static func xcodeSettings(enabled: Bool, in directory: URL) throws -> [String] {
        guard enabled else { return [] }
        let url = directory.appendingPathComponent("IncreasedMemoryLimit.entitlements")
        let data = try PropertyListSerialization.data(fromPropertyList: [key: true], format: .xml, options: 0)
        try data.write(to: url, options: .atomic)
        return ["CODE_SIGN_ENTITLEMENTS=\(url.path)"]
    }
}

extension ProvisioningProfile {
    var allowsIncreasedMemoryLimit: Bool {
        IncreasedMemoryLimit.granted(entitlements[IncreasedMemoryLimit.key]?.value)
    }

    func validateMemoryLimit(requested: Bool) throws {
        if requested && !allowsIncreasedMemoryLimit {
            throw AutoSignError.incompatibleProfile(L10n.tr("Apple 签发的描述文件未授权“提高内存上限”。请检查该应用的签名团队与权限，或取消勾选后重新安装。"))
        }
    }
}

extension StoreRecord {
    // An App ID may still authorize the capability after the user turns it off.
    // Only the installed signature tells us what to retain on the next renewal.
    var increasedMemoryLimit: Bool? {
        signedEntitlements.map(IncreasedMemoryLimit.isSigned)
    }
}
