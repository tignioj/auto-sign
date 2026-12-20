import Foundation
import CryptoKit
import Darwin
import AnisetteKit
@preconcurrency import AltSign

/// Explicit CLI-only preflight with a disposable identity and a nonexistent account.
/// Reaching Apple authentication here does not verify any real account or developer token.
@MainActor
enum LocalAuthenticationProbe {
    private static let clientInfo = "<Pixel 8><Android; 14; UQ1A.240205.004><com.apple.AuthKit/1 (com.apple.android.music/4.9.6)>"
    private static let userAgent = "akd/1.0 CFNetwork/808.1.4"

    static func run() async {
        var report: [String: Any] = [
            "source": "local-android",
            "componentsAvailable": false,
            "dataGenerated": false,
            "authenticationAttempted": false,
            "authenticationSucceeded": false,
            "realAccountUsed": false,
            "savedIdentityUsed": false,
            "realAccountTokenVerified": false,
            "phase": "components"
        ]
        defer {
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) {
                print(String(decoding: data, as: UTF8.self))
            }
        }

        AnisetteKitLogging.setLogging(false)
        do {
            // The dependency has unconditional debugLog calls even with logging disabled.
            // Discard all dependency output, then restore output before printing the report.
            let output = try SuppressedOutput()
            defer { output.restore() }

            let libraries = try BackgroundRefreshManager.applicationSupportURL()
                .appendingPathComponent("Anisette/Libraries", isDirectory: true)
            guard AnisetteClient.validateLibrariesExist(at: libraries) else { return }
            report["componentsAvailable"] = true

            let work = FileManager.default.temporaryDirectory
                .appendingPathComponent("AutoSign-AnonymousAuthProbe-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: work) }

            let client = try AnisetteClient(provisioningDir: work, clientInfo: clientInfo,
                userAgent: userAgent, provider: UnicornAnisetteDataProvider(),
                libraryDirectoryResolver: { libraries })
            let identifier = UUID()
            let deviceID = identifier.uuidString.uppercased()
            let localUserID = withUnsafeBytes(of: identifier.uuid) { bytes in
                SHA256.hash(data: Data(bytes)).map { String(format: "%02X", $0) }.joined()
            }
            let date = Date()
            let locale = Locale.current
            let timeZone = TimeZone.current
            var headers = AnisetteRequestHeaders()
            headers.contentType = "text/xml"
            headers.clientInfo = clientInfo
            headers.userAgent = userAgent
            headers.localUserID = localUserID
            headers.deviceID = deviceID
            headers.date = date
            headers.locale = locale.identifier
            headers.timeZone = timeZone.abbreviation() ?? timeZone.identifier

            report["phase"] = "device-data"
            let (values, _) = try await client.getAnisetteData(identifier: identifier,
                storage: .memory(), headers: headers)
            guard let machineID = values[AnisetteConstants.Headers.machineID], !machineID.isEmpty,
                  let oneTimePassword = values[AnisetteConstants.Headers.oneTimePassword], !oneTimePassword.isEmpty,
                  let routing = values[AnisetteConstants.Headers.routingInfo], let routingInfo = UInt64(routing) else {
                throw ProbeError.invalidDeviceData
            }
            let anisette = ALTAnisetteData(machineID: machineID, oneTimePassword: oneTimePassword,
                localUserID: localUserID, routingInfo: routingInfo, deviceUniqueIdentifier: deviceID,
                deviceSerialNumber: AnisetteConstants.defaultSerialNumber, deviceDescription: clientInfo,
                date: date, locale: locale, timeZone: timeZone)
            report["dataGenerated"] = true

            let api = ALTAppleAPI.shared
            let previousUserAgent = api.authenticationUserAgent
            let previousRefresh = api.anisetteDataRefreshHandler
            let previousResync = api.anisetteDataResyncHandler
            api.authenticationUserAgent = userAgent
            api.anisetteDataRefreshHandler = nil
            api.anisetteDataResyncHandler = nil
            defer {
                api.authenticationUserAgent = previousUserAgent
                api.anisetteDataRefreshHandler = previousRefresh
                api.anisetteDataResyncHandler = previousResync
            }

            // One fake-account authentication attempt, with no stored credentials or
            // interactive verification. The library's normal transport policy still applies.
            let email = "autosign-probe-\(UUID().uuidString.lowercased())@example.invalid"
            let password = UUID().uuidString + UUID().uuidString
            report["phase"] = "authentication"
            report["authenticationAttempted"] = true
            let succeeded: Bool = try await withCheckedThrowingContinuation { continuation in
                api.authenticate(appleID: email, password: password, anisetteData: anisette,
                    verificationHandler: nil) { account, session, error in
                        if let error { continuation.resume(throwing: error) }
                        else if account != nil && session != nil { continuation.resume(returning: true) }
                        else { continuation.resume(throwing: ProbeError.invalidAuthenticationResult) }
                    }
            }
            report["authenticationSucceeded"] = succeeded
        } catch {
            let details = AppleAuthenticationFailure.Details(error)
            if let stage = details.stage { report["stage"] = stage.rawValue }
            if let status = details.httpStatus { report["httpStatus"] = status }
            if let code = details.appleCode { report["appleCode"] = code }
            if let status = details.appleStatus { report["appleStatus"] = status }
            report["tokenCompatibilityAttempted"] = details.usedTokenCompatibility

            if let anisetteError = error as? AnisetteKit.AnisetteError {
                switch anisetteError {
                case .httpError(let status, _):
                    if (100...599).contains(status) { report["httpStatus"] = status }
                    report["failure"] = "device-data-http"
                case .adiError(let code, _):
                    report["adiErrorCode"] = Int(code)
                    report["failure"] = "device-data-adi"
                case .loaderFailed, .symbolMissing, .librariesNotFound:
                    report["phase"] = "components"
                    report["failure"] = "components-unavailable"
                default: report["failure"] = "device-data-invalid"
                }
            } else {
                report["failure"] = report["authenticationAttempted"] as? Bool == true
                    ? "authentication-rejected" : "preflight-failed"
            }
        }
    }

    private enum ProbeError: Error {
        case invalidDeviceData, invalidAuthenticationResult, outputUnavailable
    }

    private struct SuppressedOutput {
        let originalStandardOutput: Int32
        let originalStandardError: Int32

        init() throws {
            fflush(nil)
            let savedOutput = dup(STDOUT_FILENO)
            let savedError = dup(STDERR_FILENO)
            let discard = open("/dev/null", O_WRONLY)
            guard savedOutput >= 0, savedError >= 0, discard >= 0 else {
                if savedOutput >= 0 { close(savedOutput) }
                if savedError >= 0 { close(savedError) }
                if discard >= 0 { close(discard) }
                throw ProbeError.outputUnavailable
            }
            defer { close(discard) }
            guard dup2(discard, STDOUT_FILENO) >= 0, dup2(discard, STDERR_FILENO) >= 0 else {
                _ = dup2(savedOutput, STDOUT_FILENO)
                _ = dup2(savedError, STDERR_FILENO)
                close(savedOutput)
                close(savedError)
                throw ProbeError.outputUnavailable
            }
            originalStandardOutput = savedOutput
            originalStandardError = savedError
        }

        func restore() {
            fflush(nil)
            _ = dup2(originalStandardOutput, STDOUT_FILENO)
            _ = dup2(originalStandardError, STDERR_FILENO)
            close(originalStandardOutput)
            close(originalStandardError)
        }
    }
}
