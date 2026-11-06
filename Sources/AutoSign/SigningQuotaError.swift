import AutoSignLocalization
import Foundation

enum SigningQuotaError {
    static func isDeviceLimit(_ detail: String) -> Bool {
        (detail.localizedCaseInsensitiveContains("maximum number of registered")
            && detail.localizedCaseInsensitiveContains("devices"))
            || detail.range(of: #"\b5405\b"#, options: .regularExpression) != nil
    }

    static func message(teamID: String) -> String {
        L10n.tr("团队 \(teamID) 的设备注册数量已达到 Apple 上限（5405）。请在签名设置为新安装选择其他账号或团队；已有应用仍需原团队续签，不会自动换号或迁移应用数据。")
    }
}
