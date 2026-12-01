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
