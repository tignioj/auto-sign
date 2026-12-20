import AutoSignLocalization
import Foundation
@preconcurrency import AltSign

/// Only known stages and numeric status codes are included in the diagnostic line.
/// Never render the rest of NSError.userInfo: it can contain authentication data.
enum AppleAuthenticationFailure {
    enum Stage: String {
        case initialize = "init", complete, appTokens = "apptokens"
        case trustedRequest = "trusted-device-request", trustedValidate = "trusted-device-validate"
        case smsRequest = "sms-request", smsValidate = "sms-validate"

        var title: String {
            switch self {
            case .initialize: L10n.tr("登录握手")
            case .complete: L10n.tr("完成登录认证")
            case .appTokens: L10n.tr("获取开发者登录令牌")
            case .trustedRequest: L10n.tr("请求设备验证码")
            case .trustedValidate: L10n.tr("校验设备验证码")
            case .smsRequest: L10n.tr("请求短信验证码")
            case .smsValidate: L10n.tr("校验短信验证码")
            }
        }
    }

    struct Details {
        var stage: Stage?
        var httpStatus: Int?
        var appleCode: Int?
        var appleStatus: Int?
        var usedTokenCompatibility = false

        init(_ error: Error) {
            var current: NSError? = error as NSError
            // Bound traversal even if a third-party error has a cyclic chain.
            for _ in 0..<8 {
                guard let error = current else { break }
                let info = error.userInfo
                if info["AutoSignAuthenticationClient"] as? String == "macos-token-compatibility" {
                    usedTokenCompatibility = true
                }
                // Our patch preserves transport/parsing error domains too. The
                // custom fields remain safe because their values are allowlisted.
                if stage == nil, let raw = info["AutoSignAuthenticationStage"] as? String {
                    stage = Stage(rawValue: raw)
                }
                if httpStatus == nil, let status = info["AutoSignAuthenticationHTTPStatus"] as? Int,
                   (100...599).contains(status) { httpStatus = status }
                if appleStatus == nil, let status = info["AutoSignAuthenticationAppleStatus"] as? Int,
                   (0...999).contains(status) { appleStatus = status }
                if error.domain == ALTAppleAPIErrorDomain || error.domain == ALTUnderlyingAppleAPIErrorDomain {
                    if httpStatus == nil, let status = info[ALTHTTPStatusCode] as? Int,
                       (100...599).contains(status) { httpStatus = status }
                    if appleCode == nil, error.domain == ALTUnderlyingAppleAPIErrorDomain { appleCode = error.code }
                }
                current = info[NSUnderlyingErrorKey] as? NSError
            }
        }

        func summary(verificationSubmitted: Bool) -> String? {
            var parts: [String] = []
            if let stage { parts.append("\(stage.title) [\(stage.rawValue)]") }
            if usedTokenCompatibility { parts.append(L10n.tr("macOS 令牌兼容")) }
            if verificationSubmitted { parts.append(L10n.tr("已提交验证码")) }
            if let httpStatus { parts.append("HTTP=\(httpStatus)") }
            if let appleCode { parts.append("Apple=\(appleCode)") }
            if let appleStatus { parts.append("hsc=\(appleStatus)") }
            guard stage != nil || httpStatus != nil || appleCode != nil || appleStatus != nil || usedTokenCompatibility else { return nil }
            return L10n.tr("认证诊断：\(parts.joined(separator: " · "))")
        }
    }

    static func message(for error: Error, usingWindowsService: Bool, verificationSubmitted: Bool) -> String {
        let details = Details(error)
        let message: String
        switch details.appleCode {
        case -80045:
            message = usingWindowsService
                ? L10n.tr("Apple 拒绝了 Windows 设备认证（-80045）。上游也报告部分账号仍失败，请稍后重试；原账号和签名保留。")
                : L10n.tr("Apple 拒绝了当前设备认证（-80045）。请展开“设备认证服务（高级）”，配置 Windows 认证服务后重试。原账号和签名保留。")
        case -80046:
            message = L10n.tr("Apple 未完成此账号的认证（-80046）。此错误不能确定为密码错误或账号数量限制，请保留下方诊断信息以便排查。")
        case -22410 where details.stage == .appTokens:
            message = L10n.tr("Apple 未接受本次开发者令牌请求（-22410），登录未完成。请保留下方认证诊断信息以便排查。")
        default:
            message = details.httpStatus == 503
                ? L10n.tr("Apple 认证接口返回 HTTP 503，登录未完成。此状态可能来自服务暂不可用或认证请求被拒绝。")
                : error.localizedDescription
        }
        guard let summary = details.summary(verificationSubmitted: verificationSubmitted) else { return message }
        return message + "\n" + summary
    }
}
