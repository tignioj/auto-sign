// Minimal stand-in for the imported Objective-C value object; no network or credentials.
public final class ALTAnisetteData
{
    public var machineID: String
    public var oneTimePassword: String
    public var localUserID: String
    public var routingInfo: UInt64
    public var deviceUniqueIdentifier: String
    public var deviceSerialNumber: String
    public var deviceDescription: String
    public var date: Date
    public var locale: Locale
    public var timeZone: TimeZone
    public init(machineID: String, oneTimePassword: String, localUserID: String, routingInfo: UInt64,
                deviceUniqueIdentifier: String, deviceSerialNumber: String, deviceDescription: String,
                date: Date, locale: Locale, timeZone: TimeZone)
    {
        self.machineID = machineID; self.oneTimePassword = oneTimePassword; self.localUserID = localUserID
        self.routingInfo = routingInfo; self.deviceUniqueIdentifier = deviceUniqueIdentifier
        self.deviceSerialNumber = deviceSerialNumber; self.deviceDescription = deviceDescription
        self.date = date; self.locale = locale; self.timeZone = timeZone
    }
}
let ALTUnderlyingAppleAPIErrorDomain = "Apple.APIError"

// INSERT COMPATIBILITY HELPER HERE

let compatibilityApp = "com.apple.gs.xcode.auth"
let compatibilityParameters: [String: Any] = ["o": "apptokens", "app": [compatibilityApp]]
let compatibilityError = NSError(domain: ALTUnderlyingAppleAPIErrorDomain, code: -80046,
    userInfo: [NSLocalizedDescriptionKey: "fixture refusal", "AutoSignAuthenticationStage": "apptokens"])

func fixtureAnisette(_ description: String = "<PC> <Windows;6.2> <iTunes>") -> ALTAnisetteData
{
    ALTAnisetteData(machineID: "machine-fixture", oneTimePassword: "otp-fixture", localUserID: "local-fixture",
        routingInfo: 1234, deviceUniqueIdentifier: "device-fixture", deviceSerialNumber: "serial-fixture",
        deviceDescription: description, date: Date(timeIntervalSince1970: 1_700_000_000),
        locale: Locale(identifier: "en_US"), timeZone: TimeZone(secondsFromGMT: 3600)!)
}

func assertDeviceUnchanged(_ original: ALTAnisetteData, _ copy: ALTAnisetteData)
{
    precondition(copy.machineID == original.machineID && copy.oneTimePassword == original.oneTimePassword)
    precondition(copy.localUserID == original.localUserID && copy.routingInfo == original.routingInfo)
    precondition(copy.deviceUniqueIdentifier == original.deviceUniqueIdentifier)
    precondition(copy.deviceSerialNumber == original.deviceSerialNumber)
    precondition(copy.date == original.date && copy.locale == original.locale && copy.timeZone == original.timeZone)
}

// Success preserves the exact accepted data object and returns a session-local UA.
for description in ["<PC> <Windows;6.2> <iTunes>", "<Pixel> <Android;14> <Music>"]
{
    let original = fixtureAnisette(description)
    var calls = 0
    var completions = 0
    var accepted: ALTAnisetteData?
    AutoSignDeveloperTokenCompatibility.fetch(app: compatibilityApp, parameters: compatibilityParameters, anisetteData: original,
        send: { data, userAgent, reply in
            calls += 1
            if calls == 1
            {
                precondition(data === original && userAgent == nil)
                reply(.failure(compatibilityError))
            }
            else
            {
                precondition(calls == 2 && data !== original)
                precondition(data.deviceDescription == AutoSignDeveloperTokenCompatibility.clientInfo)
                precondition(userAgent == AutoSignDeveloperTokenCompatibility.userAgent)
                assertDeviceUnchanged(original, data)
                accepted = data
                reply(.success("token-fixture"))
            }
        }, completion: { result in
            completions += 1
            guard case .success(let token) = result else { preconditionFailure() }
            precondition(token.value == "token-fixture" && token.anisetteData === accepted)
            precondition(token.userAgent == AutoSignDeveloperTokenCompatibility.userAgent)
        })
    precondition(calls == 2 && completions == 1 && original.deviceDescription == description)
}

// Already-working sessions never change their claim or gain a user-agent override.
let working = fixtureAnisette()
var workingCalls = 0
AutoSignDeveloperTokenCompatibility.fetch(app: compatibilityApp, parameters: compatibilityParameters, anisetteData: working,
    send: { data, userAgent, reply in
        workingCalls += 1
        precondition(data === working && userAgent == nil)
        reply(.success("working-token"))
    }, completion: { result in
        guard case .success(let token) = result else { preconditionFailure() }
        precondition(token.anisetteData === working && token.userAgent == nil)
    })
precondition(workingCalls == 1)

// Failure cannot recursively retry and preserves the final Apple error diagnostics.
var failedCalls = 0
var failedCompletions = 0
AutoSignDeveloperTokenCompatibility.fetch(app: compatibilityApp, parameters: compatibilityParameters, anisetteData: fixtureAnisette(),
    send: { _, _, reply in failedCalls += 1; reply(.failure(compatibilityError)) },
    completion: { result in
        failedCompletions += 1
        guard case .failure(let error) = result else { preconditionFailure() }
        let detail = error as NSError
        precondition(detail.domain == compatibilityError.domain && detail.code == compatibilityError.code)
        precondition(detail.localizedDescription == compatibilityError.localizedDescription)
        precondition(detail.userInfo["AutoSignAuthenticationStage"] as? String == "apptokens")
        precondition(detail.userInfo["AutoSignAuthenticationClient"] as? String == "macos-token-compatibility")
    })
precondition(failedCalls == 2 && failedCompletions == 1)

func refusesFallback(app: String = compatibilityApp, parameters: [String: Any] = compatibilityParameters,
                     description: String = "<PC> <Windows;6.2> <iTunes>", error: NSError = compatibilityError)
{
    var calls = 0
    var completions = 0
    let original = fixtureAnisette(description)
    AutoSignDeveloperTokenCompatibility.fetch(app: app, parameters: parameters, anisetteData: original,
        send: { data, userAgent, reply in
            calls += 1
            precondition(data === original && userAgent == nil)
            reply(.failure(error))
        }, completion: { result in
            completions += 1
            guard case .failure(let actual) = result else { preconditionFailure() }
            precondition(actual as NSError === error)
        })
    precondition(calls == 1 && completions == 1)
}
for code in [-80045, -21669, -20101, 503, 429]
{
    refusesFallback(error: NSError(domain: ALTUnderlyingAppleAPIErrorDomain, code: code))
}
refusesFallback(error: NSError(domain: NSURLErrorDomain, code: -80046))
refusesFallback(error: NSError(domain: "AltSign.AppleAPIError", code: 0, userInfo: ["AutoSignAuthenticationHTTPStatus": 503]))
for operation in ["init", "complete", "trusted-device-validate", "sms-validate", ""]
{
    refusesFallback(parameters: ["o": operation, "app": [compatibilityApp]])
}
refusesFallback(app: "com.apple.gs.icloud.auth")
refusesFallback(parameters: ["o": "apptokens", "app": ["another-app"]])
refusesFallback(description: AutoSignDeveloperTokenCompatibility.clientInfo)
refusesFallback(description: "unknown-platform")

