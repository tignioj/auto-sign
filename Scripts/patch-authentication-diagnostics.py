#!/usr/bin/env python3
"""Patch pinned AltSign authentication diagnostics and developer-token transport."""

from pathlib import Path
import hashlib
import stat
import sys


UPSTREAM_SHA256 = "6bfc4a628ff5465456ff3b4b1d3a1e4cc93fe7ded18d478c3731ea690da80bc0"
SOURCE = Path(".build/checkouts/AltSign/AltSign/Sources/ALTAppleAPI+Authentication.swift")
MARKER = "// AutoSign authentication diagnostics: error metadata only."
HELPER = '''// AutoSign authentication diagnostics: error metadata only.
private enum AutoSignAuthenticationDiagnostics
{
    static func annotate(_ error: Error, stage: String,
                         response: (Data, HTTPURLResponse)? = nil) -> NSError
    {
        let original = error as NSError
        switch stage
        {
        case "init", "complete", "apptokens", "trusted-device-request", "trusted-device-validate", "sms-request", "sms-validate": break
        default: return original
        }
        var information = original.userInfo
        information["AutoSignAuthenticationStage"] = stage
        if let (data, response) = response
        {
            information["AutoSignAuthenticationHTTPStatus"] = response.statusCode
            // Copy only the numeric status, never the response or authentication material.
            if let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            {
                let body = root["Response"] as? [String: Any] ?? root
                let status = body["Status"] as? [String: Any] ?? body
                if let code = status["hsc"] as? Int
                {
                    information["AutoSignAuthenticationAppleStatus"] = code
                }
            }
        }
        return NSError(domain: original.domain, code: original.code, userInfo: information)
    }
}

'''

RETRY_HELPER = Path(__file__).with_name("AuthenticationTokenRetry.swift").read_text() + "\n"
RETRY_MARKER = "// AutoSign developer-token transport: narrowly bounded retries, no account reauthentication."
COMPATIBILITY_HELPER = Path(__file__).with_name("DeveloperTokenCompatibility.swift").read_text() + "\n"
COMPATIBILITY_MARKER = "// AutoSign token-only compatibility: preserve the provider's device and SRP session."
CLIENT_DATA_MARKER = "    // AutoSign client-provided data: include the provider's matching identity metadata.\n"
SESSION_HEADER = SOURCE.parents[1] / "Apple API/ALTAppleAPISession.h"
APPLE_API = SOURCE.parents[1] / "Apple API/ALTAppleAPI.m"
SESSION_HEADER_SHA256 = "fa979571c99bf8bfaceba88a7b9aeb68a82b9606a40e645b3698deff9a8b3bb1"
SESSION_USER_AGENT = "@property (nonatomic, copy, nullable) NSString *autosignDeveloperUserAgent;\n"
TRANSPORT_SIGNATURE = "    func sendGSARequest(_ request: URLRequest, completionHandler: @escaping (Result<(Data, HTTPURLResponse), Error>) -> Void)"
TRANSPORT_ONCE_SIGNATURE = TRANSPORT_SIGNATURE.replace("sendGSARequest(", "sendGSARequestOnce(")
TRANSPORT_WRAPPER = TRANSPORT_SIGNATURE + '''
    {
        AutoSignAuthenticationTokenRetry.send(request,
            sendOnce: { request, reply in self.sendGSARequestOnce(request, completionHandler: reply) },
            schedule: { delay, retry in
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { retry() }
            }, completion: completionHandler)
    }

'''

FAILURE = "completionHandler(.failure(error))"
STAGE_LINE = '        let stage = requestParameters["o"] as? String ?? ""\n'


def failure(stage, response=False):
    value = "stage" if stage == "stage" else '"' + stage + '"'
    metadata = ", response: try? result.get()" if response else ""
    return f"completionHandler(.failure(AutoSignAuthenticationDiagnostics.annotate(error, stage: {value}{metadata})))"


# In each method these are the existing error exits, in source order. The
# callback's Result is consulted only after failure to retain HTTP/hsc context.
METHODS = [
    ("requestTrustedDeviceTwoFactorCode", "requestSMSTwoFactorCode", [
        failure("trusted-device-validate", True),
        failure("trusted-device-validate"),
        failure("trusted-device-request", True),
    ]),
    ("requestSMSTwoFactorCode", "fetchAccount", [
        failure("sms-request"),
        failure("sms-validate", True),
        failure("sms-validate"),
        failure("sms-request", True),
    ]),
    ("sendAuthenticationRequest", "makeTwoFactorCodeRequest", [
        failure("stage", True),
        failure("stage"),
    ]),
]


def replace_once(source, old, new):
    if source.count(old) != 1:
        raise ValueError("Pinned AltSign authentication source changed; review the diagnostics patch.")
    return source.replace(old, new, 1)


def transform(source, reverse=False):
    for name, following, replacements in METHODS:
        start = source.index("    func " + name + "(")
        end = source.index("    func " + following + "(", start)
        method = source[start:end]
        if reverse:
            for replacement in replacements:
                method = replace_once(method, replacement, FAILURE)
        else:
            pieces = method.split(FAILURE)
            if len(pieces) != len(replacements) + 1:
                raise ValueError("Pinned AltSign authentication error exits changed; review the diagnostics patch.")
            method = pieces[0] + "".join(replacement + piece for replacement, piece in zip(replacements, pieces[1:]))
        if name == "sendAuthenticationRequest":
            if reverse:
                method = replace_once(method, STAGE_LINE, "")
            else:
                method = replace_once(method, "    {\n        do", "    {\n" + STAGE_LINE + "        do")
        source = source[:start] + method + source[end:]
    if reverse:
        return replace_once(source, HELPER, "")
    return replace_once(source, "public extension ALTAppleAPIError\n", HELPER + "public extension ALTAppleAPIError\n")


def transform_transport(source, reverse=False):
    old_header = '"Content-Type": "text/x-xml-plist"'
    new_header = '"Content-Type": "text/xml"'
    old, new = (new_header, old_header) if reverse else (old_header, new_header)
    if source.count(old) != 2:
        raise ValueError("Pinned AltSign XML request headers changed; review the authentication patch.")
    source = source.replace(old, new)
    if reverse:
        source = replace_once(source, TRANSPORT_WRAPPER + TRANSPORT_ONCE_SIGNATURE, TRANSPORT_SIGNATURE)
        return replace_once(source, RETRY_HELPER, "")
    source = replace_once(source, TRANSPORT_SIGNATURE, TRANSPORT_WRAPPER + TRANSPORT_ONCE_SIGNATURE)
    return replace_once(source, "public extension ALTAppleAPIError\n", RETRY_HELPER + "public extension ALTAppleAPIError\n")


def transform_compatibility(source, reverse=False):
    original_call = "self.fetchAuthToken(app: app, parameters: parameters, context: context, anisetteData: anisetteData) { (result) in"
    compatible_call = '''AutoSignDeveloperTokenCompatibility.fetch(app: app, parameters: parameters, anisetteData: anisetteData,
                                            send: { data, userAgent, reply in
                                                self.fetchAuthToken(app: app, parameters: parameters, context: context,
                                                    anisetteData: data, userAgentOverride: userAgent, completionHandler: reply)
                                            }) { (result) in'''
    original_session = "let session = ALTAppleAPISession(dsid: dsid, authToken: token, anisetteData: anisetteData)"
    compatible_session = '''let session = ALTAppleAPISession(dsid: dsid, authToken: token.value, anisetteData: token.anisetteData)
                                                session.autosignDeveloperUserAgent = token.userAgent'''
    token_signature = "func fetchAuthToken(app: String, parameters: [String: Any], context: GSAContext, anisetteData: ALTAnisetteData, completionHandler:"
    request_signature = "func sendAuthenticationRequest(parameters requestParameters: [String: Any], anisetteData: ALTAnisetteData, completionHandler:"
    replacements = [
        (original_call, compatible_call),
        (original_session, compatible_session),
        (token_signature, token_signature.replace(", completionHandler:", ", userAgentOverride: String? = nil, completionHandler:")),
        (request_signature, request_signature.replace(", completionHandler:", ", userAgentOverride: String? = nil, completionHandler:")),
        ('"User-Agent": self.userAgent\n', '"User-Agent": userAgentOverride ?? self.userAgent\n'),
    ]
    for old, new in replacements:
        source = replace_once(source, new if reverse else old, old if reverse else new)
    start = source.index("    func fetchAuthToken(")
    end = source.index("    func requestTrustedDeviceTwoFactorCode(", start)
    method = source[start:end]
    old = "self.sendAuthenticationRequest(parameters: parameters, anisetteData: anisetteData)"
    new = "self.sendAuthenticationRequest(parameters: parameters, anisetteData: anisetteData, userAgentOverride: userAgentOverride)"
    method = replace_once(method, new if reverse else old, old if reverse else new)
    source = source[:start] + method + source[end:]
    if reverse:
        return replace_once(source, COMPATIBILITY_HELPER, "")
    return replace_once(source, "public extension ALTAppleAPIError\n", COMPATIBILITY_HELPER + "public extension ALTAppleAPIError\n")


def transform_client_data(source, reverse=False):
    signature = "    func makeClientDictionary(anisetteData: ALTAnisetteData) -> [String: Any]\n"
    if reverse:
        source = replace_once(source, CLIENT_DATA_MARKER, "")
    start = source.index(signature)
    end = source.index("    func refreshAnisetteData(", start)
    method = source[start:end]
    old = '            "loc": "en_US",\n'
    new = '''            "loc": anisetteData.locale.identifier,
            "X-Apple-Locale": anisetteData.locale.identifier,
            "X-Apple-I-Client-Time": self.dateFormatter.string(from: anisetteData.date),
            "X-Apple-I-TimeZone": anisetteData.timeZone.abbreviation() ?? anisetteData.timeZone.identifier,
            "X-Apple-I-MD-LU": anisetteData.localUserID,
            "X-Apple-I-MD-RINFO": anisetteData.routingInfo,
'''
    method = replace_once(method, new if reverse else old, old if reverse else new)
    source = source[:start] + method + source[end:]
    return source if reverse else replace_once(source, signature, CLIENT_DATA_MARKER + signature)


def restore_source(source):
    if CLIENT_DATA_MARKER in source:
        source = transform_client_data(source, reverse=True)
    if COMPATIBILITY_MARKER in source:
        source = transform_compatibility(source, reverse=True)
    if RETRY_MARKER in source:
        source = transform_transport(source, reverse=True)
    original = transform(source, reverse=True) if MARKER in source else source
    if hashlib.sha256(original.encode()).hexdigest() != UPSTREAM_SHA256:
        raise ValueError("Pinned AltSign authentication source changed; review the diagnostics patch.")
    return original


def patch_source(source):
    return transform_client_data(transform_compatibility(transform_transport(transform(restore_source(source)))))


def patch_session_header(source):
    original = replace_once(source, SESSION_USER_AGENT, "") if SESSION_USER_AGENT in source else source
    if hashlib.sha256(original.encode()).hexdigest() != SESSION_HEADER_SHA256:
        raise ValueError("Pinned AltSign session declaration changed; review the developer identity patch.")
    anchor = "@property (nonatomic, copy) NSString *authToken;\n"
    return replace_once(original, anchor, anchor + SESSION_USER_AGENT)


def patch_developer_requests(source):
    # Scope the replacement to the three developer APIs and keep existing build
    # patches (certificate filters / Intel BOOL callback) byte-for-byte intact.
    old = '@"User-Agent": @"Xcode",'
    new = '@"User-Agent": session.autosignDeveloperUserAgent ?: @"Xcode",'
    if source.count(new) == 3 and old not in source:
        return source
    if source.count(old) != 3 or new in source:
        raise ValueError("Pinned AltSign developer request headers changed; review the identity patch.")
    for name in ["sendRequestWithURL:", "sendServicesRequest:", "sendFeatureServicesRequest:"]:
        start = source.index("- (void)" + name)
        end = source.find("\n- (", start + 1)
        if end == -1:
            end = len(source)
        method = replace_once(source[start:end], old, new)
        source = source[:start] + method + source[end:]
    return source


def write_if_changed(path, patched):
    source = path.read_text()
    if patched == source:
        return
    mode = path.stat().st_mode
    path.chmod(mode | stat.S_IWUSR)
    try:
        path.write_text(patched)
    finally:
        path.chmod(mode)


def patch_file(path):
    write_if_changed(path, patch_source(path.read_text()))


def patch_checkout():
    # Validate all files before writing so an unexpected upstream change cannot
    # leave only part of the session propagation patch installed.
    pending = [
        (SOURCE, patch_source(SOURCE.read_text())),
        (SESSION_HEADER, patch_session_header(SESSION_HEADER.read_text())),
        (APPLE_API, patch_developer_requests(APPLE_API.read_text())),
    ]
    for path, patched in pending:
        write_if_changed(path, patched)


if __name__ == "__main__":
    try:
        if len(sys.argv) > 1:
            patch_file(Path(sys.argv[1]))
        else:
            patch_checkout()
    except (OSError, ValueError) as error:
        raise SystemExit(str(error))
