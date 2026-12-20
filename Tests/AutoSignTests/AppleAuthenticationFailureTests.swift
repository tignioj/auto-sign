import AutoSignLocalization
import Foundation
import Testing
@preconcurrency import AltSign
@testable import AutoSign

@Test(arguments: ["init", "complete", "apptokens", "trusted-device-request", "trusted-device-validate", "sms-request", "sms-validate"])
func authenticationDiagnosticsIdentifyTheFailingStepWithoutInterpreting503(stage: String) throws {
    let error = NSError(domain: ALTAppleAPIErrorDomain, code: 3000, userInfo: [
        "AutoSignAuthenticationStage": stage,
        "AutoSignAuthenticationHTTPStatus": 503
    ])
    let details = AppleAuthenticationFailure.Details(error)
    #expect(details.stage?.rawValue == stage)
    #expect(details.httpStatus == 503)
    #expect(details.appleCode == nil)
    let message = AppleAuthenticationFailure.message(for: error, usingWindowsService: true, verificationSubmitted: true)
    #expect(message.contains("[\(stage)]"))
    #expect(message.contains("HTTP=503"))
    #expect(message.contains(AppLanguage.current == .english ? "Verification code submitted" : "已提交验证码"))
    #expect(message.contains(AppLanguage.current == .english ? "may reflect" : "可能来自"))
}

@Test func authenticationDiagnosticsFindAppleRejectionInsideAnErrorWrapper() {
    let apple = NSError(domain: ALTUnderlyingAppleAPIErrorDomain, code: -80046, userInfo: [
        "AutoSignAuthenticationStage": "apptokens",
        "AutoSignAuthenticationHTTPStatus": 200,
        "AutoSignAuthenticationAppleStatus": 500
    ])
    let wrapper = NSError(domain: "Fixture.Wrapper", code: 1, userInfo: [NSUnderlyingErrorKey: apple])
    let details = AppleAuthenticationFailure.Details(wrapper)
    #expect(details.stage == .appTokens)
    #expect(details.httpStatus == 200)
    #expect(details.appleCode == -80046)
    #expect(details.appleStatus == 500)
    let message = AppleAuthenticationFailure.message(for: wrapper, usingWindowsService: true, verificationSubmitted: true)
    #expect(message.contains("[apptokens]"))
    #expect(message.contains("Apple=-80046"))
    #expect(message.contains("hsc=500"))
    #expect(message.contains(AppLanguage.current == .english ? "does not establish" : "不能确定"))
    #expect(!message.contains("Fixture.Wrapper"))
}

@Test func authenticationDiagnosticAllowlistDoesNotExposeErrorPayloads() throws {
    let sensitive = "fixture-token-do-not-display"
    let error = NSError(domain: ALTUnderlyingAppleAPIErrorDomain, code: -80046, userInfo: [
        NSLocalizedDescriptionKey: sensitive,
        "AutoSignAuthenticationStage": sensitive,
        "AutoSignAuthenticationHTTPStatus": 200,
        "AutoSignAuthenticationAppleStatus": 500,
        "request": ["password": sensitive, "security-code": "123456"],
        "response": Data(sensitive.utf8),
        "email": "private@example.test",
        "authToken": sensitive
    ])
    let details = AppleAuthenticationFailure.Details(error)
    #expect(details.stage == nil)
    let summary = try #require(details.summary(verificationSubmitted: false))
    let message = AppleAuthenticationFailure.message(for: error, usingWindowsService: true, verificationSubmitted: false)
    for output in [summary, message] {
        #expect(output.contains("Apple=-80046"))
        for secret in [sensitive, "123456", "private@example.test", "security-code", "authToken"] {
            #expect(!output.contains(secret))
        }
    }
}

@Test func matchingNumbersInUnrelatedErrorsDoNotBecomeAppleAuthenticationFailures() {
    let error = NSError(domain: NSURLErrorDomain, code: -80046, userInfo: [
        NSLocalizedDescriptionKey: "Fixture transport failure",
        ALTHTTPStatusCode: 503
    ])
    let details = AppleAuthenticationFailure.Details(error)
    #expect(details.stage == nil)
    #expect(details.httpStatus == nil)
    #expect(details.appleCode == nil)
    #expect(details.appleStatus == nil)
    #expect(details.summary(verificationSubmitted: true) == nil)
    #expect(AppleAuthenticationFailure.message(for: error, usingWindowsService: true, verificationSubmitted: true)
        == "Fixture transport failure")
}

@Test func annotatedTransportFailureKeepsItsStageWithoutInventingAppleOrHTTPStatus() {
    let original = URLError(.timedOut) as NSError
    var information = original.userInfo
    information["AutoSignAuthenticationStage"] = "init"
    let annotated = NSError(domain: original.domain, code: original.code, userInfo: information)
    let details = AppleAuthenticationFailure.Details(annotated)
    #expect(details.stage == .initialize)
    #expect(details.httpStatus == nil)
    #expect(details.appleCode == nil)
    #expect(details.appleStatus == nil)
    let message = AppleAuthenticationFailure.message(for: annotated, usingWindowsService: true, verificationSubmitted: false)
    #expect(message.hasPrefix(original.localizedDescription + "\n"))
    #expect(message.contains("[init]"))
    #expect(!message.contains("HTTP="))
    #expect(!message.contains("Apple="))
}

@Test func annotatedPlistParsingFailureKeepsSuccessfulHTTPStatusAndOriginalError() {
    let original = NSError(domain: NSCocoaErrorDomain, code: 3840, userInfo: [
        NSLocalizedDescriptionKey: "Fixture invalid property list"
    ])
    var information = original.userInfo
    information["AutoSignAuthenticationStage"] = "trusted-device-validate"
    information["AutoSignAuthenticationHTTPStatus"] = 200
    let annotated = NSError(domain: original.domain, code: original.code, userInfo: information)
    let details = AppleAuthenticationFailure.Details(annotated)
    #expect(details.stage == .trustedValidate)
    #expect(details.httpStatus == 200)
    #expect(details.appleCode == nil)
    #expect(details.appleStatus == nil)
    let message = AppleAuthenticationFailure.message(for: annotated, usingWindowsService: true, verificationSubmitted: true)
    #expect(message.hasPrefix("Fixture invalid property list\n"))
    #expect(message.contains("[trusted-device-validate]"))
    #expect(message.contains("HTTP=200"))
    #expect(!message.contains("Apple="))
}

@Test func malformedOrOutOfRangeDiagnosticValuesAreNotDisplayed() {
    let invalidValues: [(Any, Any)] = [("503", "500"), (99, -1), (600, 1000), (503.5, 500.5)]
    for (http, apple) in invalidValues {
        let error = NSError(domain: ALTAppleAPIErrorDomain, code: 3000, userInfo: [
            "AutoSignAuthenticationStage": "unknown-stage-with-user-content",
            "AutoSignAuthenticationHTTPStatus": http,
            "AutoSignAuthenticationAppleStatus": apple
        ])
        let details = AppleAuthenticationFailure.Details(error)
        #expect(details.stage == nil)
        #expect(details.httpStatus == nil)
        #expect(details.appleStatus == nil)
        #expect(details.summary(verificationSubmitted: true) == nil)
    }
}

@Test func existingAltSignHTTPMetadataAndUnrelatedErrorsRemainCompatible() {
    let legacyHTTP = NSError(domain: ALTAppleAPIErrorDomain, code: 3000, userInfo: [ALTHTTPStatusCode: 503])
    let details = AppleAuthenticationFailure.Details(legacyHTTP)
    #expect(details.httpStatus == 503)
    #expect(details.stage == nil)
    let cancelled = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError,
        userInfo: [NSLocalizedDescriptionKey: "Fixture cancelled operation"])
    #expect(AppleAuthenticationFailure.message(for: cancelled, usingWindowsService: false, verificationSubmitted: false)
        == "Fixture cancelled operation")
    let original = NSError(domain: ALTAppleAPIErrorDomain, code: 3002,
        userInfo: [NSLocalizedDescriptionKey: "Fixture incorrect credentials"])
    #expect(AppleAuthenticationFailure.message(for: original, usingWindowsService: false, verificationSubmitted: false)
        == "Fixture incorrect credentials")
}

@Test func knownDeviceAuthenticationRejectionKeepsProviderSpecificGuidance() {
    let error = NSError(domain: ALTUnderlyingAppleAPIErrorDomain, code: -80045)
    let local = AppleAuthenticationFailure.message(for: error, usingWindowsService: false, verificationSubmitted: false)
    let windows = AppleAuthenticationFailure.message(for: error, usingWindowsService: true, verificationSubmitted: false)
    #expect(local.contains(AppLanguage.current == .english ? "configure a Windows authentication service" : "配置 Windows 认证服务"))
    #expect(windows.contains(AppLanguage.current == .english ? "Windows device authentication" : "Windows 设备认证"))
    #expect(local.contains("Apple=-80045"))
    #expect(windows.contains("Apple=-80045"))
}

@Test func authenticationDiagnosticsShowTheAllowlistedTokenCompatibilityAttempt() throws {
    let rejected = NSError(domain: ALTUnderlyingAppleAPIErrorDomain, code: -80046, userInfo: [
        "AutoSignAuthenticationStage": "apptokens",
        "AutoSignAuthenticationHTTPStatus": 200,
        "AutoSignAuthenticationAppleStatus": 400,
        "AutoSignAuthenticationClient": "macos-token-compatibility"
    ])
    let wrapper = NSError(domain: "Fixture.Wrapper", code: 1, userInfo: [NSUnderlyingErrorKey: rejected])
    let details = AppleAuthenticationFailure.Details(wrapper)
    #expect(details.usedTokenCompatibility)
    let summary = try #require(details.summary(verificationSubmitted: true))
    #expect(summary.contains(AppLanguage.current == .english ? "macOS token compatibility" : "macOS 令牌兼容"))
    #expect(summary.contains("[apptokens]"))
    #expect(summary.contains("HTTP=200"))
    #expect(summary.contains("Apple=-80046"))
    #expect(summary.contains("hsc=400"))
}

@Test func arbitraryAuthenticationClientMetadataIsNeverDisplayed() {
    let values: [Any] = ["untrusted-client-secret", true, 7]
    for value in values {
        let error = NSError(domain: ALTAppleAPIErrorDomain, code: 3000,
            userInfo: ["AutoSignAuthenticationClient": value])
        let details = AppleAuthenticationFailure.Details(error)
        #expect(!details.usedTokenCompatibility)
        #expect(details.summary(verificationSubmitted: false) == nil)
    }
}

@Test(arguments: [200, 503])
func developerTokenRejectionTakesPrecedenceOverHTTPStatusWithoutExposingSecrets(httpStatus: Int) {
    let password = "fixture-password-do-not-display"
    let token = "fixture-token-do-not-display"
    let rejected = NSError(domain: ALTUnderlyingAppleAPIErrorDomain, code: -22410, userInfo: [
        NSLocalizedDescriptionKey: token,
        "AutoSignAuthenticationStage": "apptokens",
        "AutoSignAuthenticationHTTPStatus": httpStatus,
        "AutoSignAuthenticationAppleStatus": 200,
        "AutoSignAuthenticationClient": "macos-token-compatibility",
        "request": ["password": password, "security-code": "123456"],
        "response": Data(token.utf8),
        "authToken": token
    ])
    let wrapper = NSError(domain: "Fixture.Wrapper", code: 1, userInfo: [
        NSLocalizedDescriptionKey: password,
        NSUnderlyingErrorKey: rejected
    ])
    let message = AppleAuthenticationFailure.message(for: wrapper, usingWindowsService: true, verificationSubmitted: true)
    let expected = AppLanguage.current == .english
        ? "Apple did not accept this developer token request (-22410), so sign-in did not complete. Keep the authentication diagnostics below for troubleshooting."
        : "Apple 未接受本次开发者令牌请求（-22410），登录未完成。请保留下方认证诊断信息以便排查。"
    #expect(message.hasPrefix(expected + "\n"))
    #expect(message.contains("[apptokens]"))
    #expect(message.contains("HTTP=\(httpStatus)"))
    #expect(message.contains("Apple=-22410"))
    #expect(message.contains("hsc=200"))
    #expect(message.contains(AppLanguage.current == .english ? "macOS token compatibility" : "macOS 令牌兼容"))
    #expect(message.contains(AppLanguage.current == .english ? "Verification code submitted" : "已提交验证码"))
    for secret in [password, token, "123456", "security-code", "authToken"] {
        #expect(!message.contains(secret))
    }
}

@Test(arguments: ["init", "complete", "trusted-device-request", "trusted-device-validate", "sms-request", "sms-validate", "unknown"])
func matchingAppleCodeAtOtherStagesKeepsItsOriginalMessage(stage: String) {
    let error = NSError(domain: ALTUnderlyingAppleAPIErrorDomain, code: -22410, userInfo: [
        NSLocalizedDescriptionKey: "Fixture stage-specific authentication failure",
        "AutoSignAuthenticationStage": stage,
        "AutoSignAuthenticationHTTPStatus": 200,
        "AutoSignAuthenticationAppleStatus": 200
    ])
    let message = AppleAuthenticationFailure.message(for: error, usingWindowsService: true, verificationSubmitted: true)
    #expect(message.hasPrefix("Fixture stage-specific authentication failure\n"))
    #expect(message.contains("Apple=-22410"))
    #expect(!message.contains(AppLanguage.current == .english ? "developer token request" : "开发者令牌请求"))
}

@Test func developerTokenStageDoesNotTurnAnUnrelatedErrorIntoAnAppleRejection() {
    let error = NSError(domain: NSCocoaErrorDomain, code: -22410, userInfo: [
        NSLocalizedDescriptionKey: "Fixture unrelated failure",
        "AutoSignAuthenticationStage": "apptokens",
        "AutoSignAuthenticationHTTPStatus": 200,
        "AutoSignAuthenticationAppleStatus": 200
    ])
    let message = AppleAuthenticationFailure.message(for: error, usingWindowsService: false, verificationSubmitted: false)
    #expect(message.hasPrefix("Fixture unrelated failure\n"))
    #expect(message.contains("[apptokens]"))
    #expect(!message.contains("Apple=-22410"))
    #expect(!message.contains(AppLanguage.current == .english ? "developer token request" : "开发者令牌请求"))
}
