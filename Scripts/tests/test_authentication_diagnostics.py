"""Validate the pinned patch and its actual Swift NSError metadata helper."""

import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("authentication_patch", ROOT / "Scripts/patch-authentication-diagnostics.py")
patch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(patch)


class AuthenticationDiagnosticsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.original = subprocess.check_output([
            "git", "-C", str(ROOT / ".build/checkouts/AltSign"), "show",
            "832d9cec339ea6ef6891011833dbb7227b028a29:AltSign/Sources/ALTAppleAPI+Authentication.swift",
        ], text=True)

    def test_patch_is_idempotent_and_restores_the_pinned_source(self):
        patched = patch.patch_source(self.original)
        self.assertEqual(patch.patch_source(patched), patched)
        self.assertEqual(patch.restore_source(patched), self.original)
        self.assertEqual(patched.count(patch.MARKER), 1)

    def test_upgrade_from_diagnostics_only_patch_keeps_metadata_and_adds_transport(self):
        previous = patch.transform(self.original)
        upgraded = patch.patch_source(previous)
        self.assertEqual(upgraded, patch.patch_source(self.original))
        self.assertEqual(upgraded.count('"Content-Type": "text/xml"'), 2)
        self.assertEqual(upgraded.count('"Accept": "text/x-xml-plist"'), 2)
        self.assertEqual(upgraded.count(patch.TRANSPORT_ONCE_SIGNATURE), 1)
        self.assertEqual(patch.patch_source(upgraded), upgraded)

    def test_upgrade_from_transport_patch_adds_request_local_compatibility(self):
        previous = patch.transform_transport(patch.transform(self.original))
        upgraded = patch.patch_source(previous)
        self.assertEqual(upgraded, patch.patch_source(self.original))
        self.assertEqual(patch.patch_source(upgraded), upgraded)
        self.assertIn("session.autosignDeveloperUserAgent = token.userAgent", upgraded)
        self.assertIn('"User-Agent": userAgentOverride ?? self.userAgent', upgraded)
        self.assertNotIn("authenticationUserAgent =", upgraded)

    def test_upgrade_from_compatibility_patch_adds_matching_client_data(self):
        previous = patch.transform_compatibility(patch.transform_transport(patch.transform(self.original)))
        upgraded = patch.patch_source(previous)
        self.assertEqual(upgraded, patch.patch_source(self.original))
        self.assertEqual(patch.patch_source(upgraded), upgraded)
        self.assertEqual(patch.restore_source(upgraded), self.original)
        self.assertEqual(upgraded.count(patch.CLIENT_DATA_MARKER), 1)
        # Both SRP requests share clientDictionary; apptokens calls the same factory.
        self.assertEqual(upgraded.count('"cpd": clientDictionary'), 2)
        self.assertEqual(upgraded.count('self.makeClientDictionary(anisetteData: anisetteData)'), 2)

    def test_session_and_three_developer_request_user_agents_are_guarded_and_idempotent(self):
        def original_file(name):
            return subprocess.check_output([
                "git", "-C", str(ROOT / ".build/checkouts/AltSign"), "show",
                "832d9cec339ea6ef6891011833dbb7227b028a29:AltSign/Apple API/" + name,
            ], text=True)
        header = original_file("ALTAppleAPISession.h")
        patched_header = patch.patch_session_header(header)
        self.assertEqual(patch.patch_session_header(patched_header), patched_header)
        self.assertEqual(patched_header.replace(patch.SESSION_USER_AGENT, ""), header)
        with self.assertRaises(ValueError):
            patch.patch_session_header(patched_header.replace("NSString *dsid", "NSString *anotherID"))
        source = original_file("ALTAppleAPI.m")
        # Preserve the separately installed certificate-filter patch.
        source = source.replace('@"IOS_DEVELOPMENT"}', '@"IOS_DEVELOPMENT,DEVELOPMENT", @"limit": @"200"}')
        patched = patch.patch_developer_requests(source)
        self.assertEqual(patch.patch_developer_requests(patched), patched)
        self.assertEqual(patched.count('session.autosignDeveloperUserAgent ?: @"Xcode"'), 3)
        self.assertEqual(patched.replace('session.autosignDeveloperUserAgent ?: @"Xcode"', '@"Xcode"'), source)
        with self.assertRaises(ValueError):
            patch.patch_developer_requests(patched.replace('session.autosignDeveloperUserAgent ?: @"Xcode"', '@"Xcode"', 1))

    def test_changed_upstream_and_partially_applied_patch_fail_without_writing(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "Authentication.swift"
            for value in [
                self.original.replace('"X-Xcode-Version": "27.0 (27A5218g)"', '"X-Xcode-Version": "28.0"'),
                patch.patch_source(self.original).replace(patch.failure("sms-validate", True), patch.FAILURE),
                patch.patch_source(self.original).replace('"Content-Type": "text/xml"', '"Content-Type": "text/x-xml-plist"', 1),
                patch.patch_source(self.original).replace('"X-Apple-I-MD-LU": anisetteData.localUserID,\n', ''),
                patch.patch_source(self.original).replace('"X-Apple-I-MD-RINFO": anisetteData.routingInfo,', '"X-Apple-I-MD-RINFO": "0",'),
                patch.patch_source(self.original).replace(patch.CLIENT_DATA_MARKER, ''),
            ]:
                path.write_text(value)
                with self.assertRaises(ValueError):
                    patch.patch_file(path)
                self.assertEqual(path.read_text(), value)

    def test_file_permissions_and_second_application_are_preserved(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "Authentication.swift"
            path.write_text(self.original)
            path.chmod(0o444)
            patch.patch_file(path)
            modified = path.stat().st_mtime_ns
            patch.patch_file(path)
            self.assertEqual(path.stat().st_mtime_ns, modified)
            self.assertEqual(path.stat().st_mode & 0o777, 0o444)

    def test_swift_token_transport_recovers_without_replaying_account_authentication(self):
        fixture = (ROOT / "Scripts/tests/AuthenticationTokenRetryFixture.swift").read_text()
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "TokenTransportFixture.swift"
            path.write_text("import Foundation\n" + patch.RETRY_HELPER + fixture)
            result = subprocess.run(["swift", str(path)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_swift_token_compatibility_is_once_only_copies_data_and_propagates_claim(self):
        fixture = (ROOT / "Scripts/tests/DeveloperTokenCompatibilityFixture.swift").read_text()
        fixture = fixture.replace("// INSERT COMPATIBILITY HELPER HERE", patch.COMPATIBILITY_HELPER)
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "TokenCompatibilityFixture.swift"
            path.write_text("import Foundation\n" + fixture)
            result = subprocess.run(["swift", str(path)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_swift_actual_client_data_factory_preserves_provider_identity_and_plist_types(self):
        source = patch.patch_source(self.original)
        start = source.index("    func makeClientDictionary(")
        end = source.index("    func refreshAnisetteData(", start)
        # Compile the factory actually installed in AltSign, not a test implementation.
        fixture = (ROOT / "Scripts/tests/AuthenticationClientDataFixture.swift").read_text()
        fixture = fixture.replace("// INSERT ACTUAL CLIENT DATA FACTORY HERE", source[start:end])
        stand_in = (ROOT / "Scripts/tests/DeveloperTokenCompatibilityFixture.swift").read_text().split(
            "// INSERT COMPATIBILITY HELPER HERE", 1)[0]
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "ClientDataFixture.swift"
            path.write_text("import Foundation\n" + stand_in + patch.COMPATIBILITY_HELPER + fixture)
            result = subprocess.run(["swift", str(path)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_swift_helper_keeps_error_semantics_and_only_adds_allowlisted_metadata(self):
        fixture = '''
let underlying = NSError(domain: "Fixture.Transport", code: 7)
let original = NSError(domain: "Apple.APIError", code: -80046, userInfo: [
    NSLocalizedDescriptionKey: "This action cannot be completed at this time. (-80046)",
    NSLocalizedRecoverySuggestionErrorKey: "Existing recovery suggestion",
    NSUnderlyingErrorKey: underlying,
    "ExistingValue": "preserved"
])
func response(_ status: Int, _ body: Data) -> (Data, HTTPURLResponse) {
    (body, HTTPURLResponse(url: URL(string: "https://example.test/auth")!, statusCode: status,
                          httpVersion: "HTTP/1.1", headerFields: nil)!)
}
let body = try PropertyListSerialization.data(fromPropertyList: [
    "Response": ["Status": ["ec": -80046, "hsc": 403], "unrelated": "excluded"]
], format: .xml, options: 0)
for stage in ["init", "complete", "apptokens", "trusted-device-request", "trusted-device-validate", "sms-request", "sms-validate"] {
    let result = AutoSignAuthenticationDiagnostics.annotate(original, stage: stage, response: response(200, body))
    precondition(result.domain == original.domain && result.code == original.code)
    precondition(result.localizedDescription == original.localizedDescription)
    precondition(result.localizedRecoverySuggestion == original.localizedRecoverySuggestion)
    precondition(result.userInfo[NSUnderlyingErrorKey] as? NSError === underlying)
    precondition(result.userInfo["ExistingValue"] as? String == "preserved")
    precondition(result.userInfo["AutoSignAuthenticationStage"] as? String == stage)
    precondition(result.userInfo["AutoSignAuthenticationHTTPStatus"] as? Int == 200)
    precondition(result.userInfo["AutoSignAuthenticationAppleStatus"] as? Int == 403)
    precondition(Set(result.userInfo.keys).subtracting(original.userInfo.keys) == Set([
        "AutoSignAuthenticationStage", "AutoSignAuthenticationHTTPStatus", "AutoSignAuthenticationAppleStatus"
    ]))
}
let httpError = NSError(domain: "AltSign.AppleAPIError", code: 0,
                       userInfo: [NSLocalizedFailureReasonErrorKey: "HTTP 503"])
let unavailable = AutoSignAuthenticationDiagnostics.annotate(httpError, stage: "trusted-device-validate",
                                                           response: response(503, Data("<html>Unavailable</html>".utf8)))
precondition(unavailable.domain == httpError.domain && unavailable.code == httpError.code)
precondition(unavailable.localizedFailureReason == httpError.localizedFailureReason)
precondition(unavailable.userInfo["AutoSignAuthenticationHTTPStatus"] as? Int == 503)
precondition(unavailable.userInfo["AutoSignAuthenticationAppleStatus"] == nil)
let rootBody = try PropertyListSerialization.data(fromPropertyList: ["ec": -80046, "hsc": 409], format: .xml, options: 0)
let validation = AutoSignAuthenticationDiagnostics.annotate(original, stage: "trusted-device-validate", response: response(200, rootBody))
precondition(validation.userInfo["AutoSignAuthenticationAppleStatus"] as? Int == 409)
let transport = AutoSignAuthenticationDiagnostics.annotate(underlying, stage: "init")
precondition(transport.userInfo["AutoSignAuthenticationHTTPStatus"] == nil)
precondition(transport.userInfo["AutoSignAuthenticationAppleStatus"] == nil)
let unknown = AutoSignAuthenticationDiagnostics.annotate(original, stage: "unexpected-user-value", response: response(200, body))
precondition(unknown === original)
'''
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "DiagnosticsFixture.swift"
            path.write_text("import Foundation\n" + patch.HELPER + fixture)
            result = subprocess.run(["swift", str(path)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
