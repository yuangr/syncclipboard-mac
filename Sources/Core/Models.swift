import Foundation

public enum ProfileType: String, Codable, Sendable {
    case Text
    case File
    case Image
    case Group
    case Unknown
    case None

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        self = ProfileType(rawValue: rawValue) ?? .Unknown
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public struct ProfileDto: Codable, Equatable, Sendable {
    public var type: ProfileType
    public var hash: String
    public var text: String?
    public var hasData: Bool
    public var dataName: String?
    public var transferDataHash: String?
    public var size: Int64?

    public init(
        type: ProfileType = .Text,
        hash: String = "",
        text: String? = "",
        hasData: Bool = false,
        dataName: String? = nil,
        transferDataHash: String? = nil,
        size: Int64? = nil
    ) {
        self.type = type
        self.hash = hash
        self.text = text
        self.hasData = hasData
        self.dataName = dataName
        self.transferDataHash = transferDataHash
        self.size = size
    }

    public static func == (lhs: ProfileDto, rhs: ProfileDto) -> Bool {
        return lhs.hash.caseInsensitiveCompare(rhs.hash) == .orderedSame
    }
}

public enum SyncStatus: Sendable {
    case connected
    case syncing
    case disconnected(reason: String)
    case paused
}
