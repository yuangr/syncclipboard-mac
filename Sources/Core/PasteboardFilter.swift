import Foundation

public enum PasteboardFilter {
    public static let ignoredFileTypeIdentifiers: Set<String> = [
        "public.file-url",
        "NSFilenamesPboardType",
    ]

    public static func containsFileReference(typeIdentifiers: [String]?) -> Bool {
        guard let typeIdentifiers = typeIdentifiers else { return false }
        return typeIdentifiers.contains { ignoredFileTypeIdentifiers.contains($0) }
    }
}
