import Foundation
import CryptoKit

@main
struct ProtocolTests {
    static func main() async {
        print("=== Running Protocol & Hash Verification Tests ===")

        func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
            guard condition() else {
                print("✗ \(message)")
                exit(1)
            }
        }

        // 1. Test Text Hash
        let sampleText = "SyncClipboard Swift Test"
        let expectedTextHash = "332F90DBFC11903B20289DED65ADCFB61446D8991A2A15A4E1796F1EAF7DB18D"
        let actualTextHash = HashHelper.textHash(text: sampleText)
        expect(actualTextHash == expectedTextHash, "Text hash mismatch! Got \(actualTextHash), expected \(expectedTextHash)")
        print("✓ Text Hash test passed (matches official SHA256)")

        // 2. Test File & Image Two-Stage Hash (docs/Hash.md)
        let fakeImageData = "PNG_SAMPLE_DATA".data(using: .utf8)!
        let fileName = "sample.png"
        let (contentHash, profileHash) = HashHelper.fileProfileHashes(fileName: fileName, data: fakeImageData)

        let manualContentHash = HashHelper.sha256(data: fakeImageData)
        let manualCombined = "\(fileName)|\(manualContentHash)"
        let manualProfileHash = HashHelper.sha256(data: manualCombined.data(using: .utf8)!)
        expect(contentHash == manualContentHash, "Content hash mismatch")
        expect(profileHash == manualProfileHash, "Profile hash mismatch")
        print("✓ Image/File Two-Stage Hash test passed (strictly following docs/Hash.md)")

        // 3. Unknown future profile types must not break the entire sync stream.
        let futureProfileJSON = #"{"type":"FutureType","hash":"ABC","text":"","hasData":false}"#.data(using: .utf8)!
        do {
            let futureProfile = try JSONDecoder().decode(ProfileDto.self, from: futureProfileJSON)
            expect(futureProfile.type == .Unknown, "Unknown ProfileType did not decode as .Unknown")
            print("✓ Unknown ProfileType compatibility test passed")
        } catch {
            print("✗ Unknown ProfileType compatibility test failed: \(error)")
            exit(1)
        }

        // 4. Test PasteboardFilter file reference filtering
        expect(
            PasteboardFilter.containsFileReference(typeIdentifiers: ["public.file-url", "public.utf8-plain-text"]),
            "PasteboardFilter should detect public.file-url"
        )
        expect(
            PasteboardFilter.containsFileReference(typeIdentifiers: ["NSFilenamesPboardType", "public.tiff"]),
            "PasteboardFilter should detect NSFilenamesPboardType"
        )
        expect(
            !PasteboardFilter.containsFileReference(typeIdentifiers: ["public.utf8-plain-text"]),
            "PasteboardFilter should allow plain text"
        )
        expect(
            !PasteboardFilter.containsFileReference(typeIdentifiers: ["public.png", "public.tiff"]),
            "PasteboardFilter should allow images"
        )
        expect(
            !PasteboardFilter.containsFileReference(typeIdentifiers: nil),
            "PasteboardFilter should return false for nil"
        )
        print("✓ PasteboardFilter file-reference filtering tests passed")

        // 5. Test Rime installation.yaml parsing
        let sampleInstallYAML = """
        distribution_code_name: "fcitx-rime"
        distribution_name: Rime
        installation_id: "e033fa98-667f-414a-b35d-77622e61e07d" # phone id
        sync_dir: '/Users/yuangr/RimeSync'
        rime_version: 1.16.1
        """
        let parsedInstall = RimeInstallationConfig.parse(sampleInstallYAML)
        expect(parsedInstall?.installationId == "e033fa98-667f-414a-b35d-77622e61e07d", "Rime installation_id mismatch")
        expect(parsedInstall?.syncDir == "/Users/yuangr/RimeSync", "Rime sync_dir mismatch")
        print("✓ RimeInstallationConfig parser test passed")

        // 6. Test RimeSyncSafety validation and anti-regression guards
        let validDbData = "# Rime user dictionary\n#@/db_name\trime_ice\n".data(using: .utf8)!
        let invalidDbData = "<html>404 Not Found</html>".data(using: .utf8)!
        expect(RimeSyncSafety.isValidUserDbText(validDbData), "Valid userdb header should pass")
        expect(!RimeSyncSafety.isValidUserDbText(invalidDbData), "HTML error page must fail userdb validation")
        expect(!RimeSyncSafety.isValidUserDbText(Data()), "Empty data must fail userdb validation")
        expect(RimeSyncSafety.shouldBlockRegressionUpload(localSize: 2048, remoteSize: 102400), "Shrunken local db must be blocked")
        expect(!RimeSyncSafety.shouldBlockRegressionUpload(localSize: 90000, remoteSize: 102400), "Normal local db update should be allowed")
        expect(RimeSyncSafety.shouldRecoverRemoteSelfFile(localSize: nil, remoteSize: 50000, hasUploadedBaseline: false), "Missing local self file should trigger recovery")
        expect(RimeSyncSafety.shouldRecoverRemoteSelfFile(localSize: 1024, remoteSize: 50000, hasUploadedBaseline: false), "Fresh shrunken self file should trigger recovery")
        expect(!RimeSyncSafety.shouldRecoverRemoteSelfFile(localSize: 40000, remoteSize: 50000, hasUploadedBaseline: true), "Normal existing baseline should not trigger recovery")
        print("✓ RimeSyncSafety anti-regression tests passed")

        // 7. Test WebDAV PROPFIND XML parsing across namespace styles
        let propfindXML = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:">
          <D:response>
            <D:href>/RimeSync/</D:href>
            <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>
          </D:response>
          <D:response>
            <D:href>/RimeSync/mac-squirrel/</D:href>
            <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>
          </D:response>
          <D:response>
            <D:href>/RimeSync/rime_ice.userdb.txt</D:href>
            <D:propstat>
              <D:prop>
                <D:resourcetype/>
                <D:getcontentlength>102168</D:getcontentlength>
                <D:getetag>"abc-123"</D:getetag>
                <D:getlastmodified>Wed, 02 Dec 2026 07:00:00 GMT</D:getlastmodified>
              </D:prop>
            </D:propstat>
          </D:response>
        </D:multistatus>
        """.data(using: .utf8)!
        let parsedResources = WebDAVClient.parsePropfindXML(propfindXML, baseURL: URL(string: "https://nas.example.com:5006/RimeSync/")!)
        expect(parsedResources.count == 2, "Expected 2 child WebDAV resources, got \(parsedResources.count)")
        expect(parsedResources[0].name == "mac-squirrel" && parsedResources[0].isDirectory, "First child should be mac-squirrel directory")
        expect(parsedResources[1].name == "rime_ice.userdb.txt" && !parsedResources[1].isDirectory && parsedResources[1].contentLength == 102168, "Second child file metadata mismatch")
        print("✓ WebDAV PROPFIND XML parser tests passed")

        // 8. Test RimeDictManifest JSON decoding & RimeStaticDictSafety protected path checks
        let manifestJSON = """
        {
          "version": "20261202-927e1cf-55df734",
          "sha256": "abc123",
          "size": 12345,
          "updatedAt": "2026-12-02T10:00:00Z",
          "fileName": "rime-dicts.zip"
        }
        """.data(using: .utf8)!
        if let decodedManifest = try? JSONDecoder().decode(RimeDictManifest.self, from: manifestJSON) {
            expect(decodedManifest.version == "20261202-927e1cf-55df734", "Manifest version mismatch")
            expect(decodedManifest.sha256 == "abc123", "Manifest sha256 mismatch")
        } else {
            expect(false, "Failed to decode RimeDictManifest JSON")
        }
        expect(RimeStaticDictSafety.isProtectedPath("installation.yaml"), "installation.yaml must be protected")
        expect(RimeStaticDictSafety.isProtectedPath("default.custom.yaml"), "default.custom.yaml must be protected")
        expect(RimeStaticDictSafety.isProtectedPath("rime_ice.custom.yaml"), "*.custom.yaml must be protected")
        expect(RimeStaticDictSafety.isProtectedPath("sync/e033fa98/rime_ice.userdb.txt"), "sync/ must be protected")
        expect(RimeStaticDictSafety.isProtectedPath("rime_ice.userdb/001.ldb"), "*.userdb/ must be protected")
        expect(RimeStaticDictSafety.isProtectedPath("../escape.txt"), "Path traversal must be rejected")
        expect(!RimeStaticDictSafety.isSafeArchiveEntryPath("/etc/passwd"), "Absolute path must be rejected")
        expect(!RimeStaticDictSafety.isProtectedPath("cn_dicts/base.dict.yaml"), "cn_dicts must be allowed")
        expect(!RimeStaticDictSafety.isProtectedPath("cn_dicts_frost/ext.dict.yaml"), "cn_dicts_frost must be allowed")
        print("✓ RimeStaticDictSafety & RimeDictManifest tests passed")

        // Live checks are opt-in so the default test suite never reads user
        // credentials or contacts/mutates a real SyncClipboard installation.
        guard ProcessInfo.processInfo.environment["SYNC_CLIPBOARD_LIVE_TEST"] == "1" else {
            print("⊘ Live NAS test skipped (set SYNC_CLIPBOARD_LIVE_TEST=1 to enable)")
            print("=== All Offline Verification Tests Passed Successfully! ===")
            return
        }

        // 4. Test Live NAS Server Communication (read-only)
        do {
            let version = try await SyncHTTPClient.shared.getVersion()
            print("✓ Live NAS Server Version: \(version)")
            expect(!version.isEmpty, "Server returned an empty version")

            if let profile = try await SyncHTTPClient.shared.getCurrentProfile() {
                print("✓ Live NAS Current Profile: type=\(profile.type.rawValue), hash=\(profile.hash.prefix(8))...")
            }
            print("=== All Verification Tests Passed Successfully! ===")
        } catch {
            print("✗ Live server test failed: \(error.localizedDescription)")
            exit(1)
        }
    }
}
