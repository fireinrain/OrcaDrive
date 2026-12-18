import CryptoKit
import Foundation

/// Device identity: a ULID minted on first launch and kept locally.
public struct DriveDeviceID: Hashable, Codable, Sendable, RawRepresentable {
    public let rawValue: ULID

    public init(rawValue: ULID) { self.rawValue = rawValue }
    public init() { self.rawValue = ULID.generate() }
}

public enum IndexProtocolError: Swift.Error, Equatable, Sendable {
    case invalidMagic
    case unsupportedProtocol(Int)
    case readerTooOld(minReader: Int)
    case invalidRevision
    case invalidBaseRevision
    case hashMismatch
    case malformedPayload
}

/// One record of the OrcaDrive remote index log (ADR-007).
///
/// The log is append-only and hash-chained: each record names the hash of its
/// predecessor and the revision it was based on, so concurrent writers are
/// detected instead of overwriting each other.
public struct IndexRecord: Hashable, Sendable {
    public static let magic = "ORCA"
    public static let currentProtocol = 1
    public static let currentSchema = 1

    public var messageProtocol: Int
    public var schema: Int
    public var minReader: Int
    public var capabilities: Set<String>
    public var deviceID: DriveDeviceID
    public var deviceSequence: Int64
    public var baseRevision: Int64
    public var revision: Int64
    public var previousHash: Data?
    public var payload: IndexPayload
    public var extensionFields: [String: JSONValue]

    public init(
        messageProtocol: Int = IndexRecord.currentProtocol,
        schema: Int = IndexRecord.currentSchema,
        minReader: Int = 1,
        capabilities: Set<String> = [],
        deviceID: DriveDeviceID,
        deviceSequence: Int64,
        baseRevision: Int64,
        revision: Int64,
        previousHash: Data? = nil,
        payload: IndexPayload,
        extensionFields: [String: JSONValue] = [:]
    ) {
        self.messageProtocol = messageProtocol
        self.schema = schema
        self.minReader = minReader
        self.capabilities = capabilities
        self.deviceID = deviceID
        self.deviceSequence = deviceSequence
        self.baseRevision = baseRevision
        self.revision = revision
        self.previousHash = previousHash
        self.payload = payload
        self.extensionFields = extensionFields
    }

    /// Canonical hash used for the chain and for read-back verification.
    public func contentHash() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let canonical = try encoder.encode(self)
        return Data(SHA256.hash(data: canonical))
    }

    /// Structural and chain validation against the previously known record.
    public func validate(previous: IndexRecord?) throws {
        guard messageProtocol <= Self.currentProtocol else {
            throw IndexProtocolError.unsupportedProtocol(messageProtocol)
        }
        guard minReader <= Self.currentProtocol else {
            throw IndexProtocolError.readerTooOld(minReader: minReader)
        }
        guard revision > baseRevision, baseRevision >= 0 else {
            throw IndexProtocolError.invalidRevision
        }
        if let previous {
            guard baseRevision == previous.revision else {
                throw IndexProtocolError.invalidBaseRevision
            }
            guard previousHash == (try previous.contentHash()) else {
                throw IndexProtocolError.hashMismatch
            }
        } else if baseRevision != 0 {
            throw IndexProtocolError.invalidBaseRevision
        }
    }
}

// MARK: - Payload

/// Typed payload with an opaque body.
///
/// Unknown payload types survive a decode/encode cycle unchanged, which is the
/// forward-compatibility rule of ADR-007.
public struct IndexPayload: Hashable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case put
        case remove
        case snapshot
    }

    public let type: String
    public let body: JSONValue

    public init(type: String, body: JSONValue) {
        self.type = type
        self.body = body
    }

    public static func put(_ item: DriveItem) throws -> IndexPayload {
        IndexPayload(type: Kind.put.rawValue, body: try JSONValue(encoding: item))
    }

    public static func remove(_ itemID: DriveItemID) -> IndexPayload {
        IndexPayload(type: Kind.remove.rawValue, body: .object(["itemID": .string(itemID.rawValue.description)]))
    }

    public static func snapshot(_ snapshot: IndexSnapshot) throws -> IndexPayload {
        IndexPayload(type: Kind.snapshot.rawValue, body: try JSONValue(encoding: snapshot))
    }

    public func item() throws -> DriveItem? {
        guard type == Kind.put.rawValue else { return nil }
        return try JSONValue.decode(DriveItem.self, from: body)
    }

    public func removedItemID() throws -> DriveItemID? {
        guard type == Kind.remove.rawValue, case .string(let raw)? = body["itemID"],
            let ulid = ULID(raw)
        else { return nil }
        return DriveItemID(rawValue: ulid)
    }

    public func snapshotValue() throws -> IndexSnapshot? {
        guard type == Kind.snapshot.rawValue else { return nil }
        return try JSONValue.decode(IndexSnapshot.self, from: body)
    }
}

extension IndexPayload: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(JSONValue.self)
        guard case .object(let object) = value,
            case .string(let type)? = object["type"]
        else {
            throw IndexProtocolError.malformedPayload
        }
        var body = object
        body["type"] = nil
        self.init(type: type, body: .object(body))
    }

    public func encode(to encoder: Encoder) throws {
        var object: [String: JSONValue]
        if case .object(let body) = self.body {
            object = body
        } else {
            object = ["body": self.body]
        }
        object["type"] = .string(type)
        var container = encoder.singleValueContainer()
        try container.encode(JSONValue.object(object))
    }
}

/// Full-state payload used for snapshots and initial publication.
public struct IndexSnapshot: Hashable, Codable, Sendable {
    public var revision: Int64
    public var items: [DriveItem]
    public var tombstones: [DriveItemID]

    public init(revision: Int64, items: [DriveItem], tombstones: [DriveItemID] = []) {
        self.revision = revision
        self.items = items
        self.tombstones = tombstones
    }
}

// MARK: - Envelope coding

extension IndexRecord: Codable {
    private enum CodingKeys: String, CodingKey {
        case magic
        case messageProtocol = "protocol"
        case schema
        case minReader
        case capabilities
        case device
        case deviceSequence = "deviceSeq"
        case baseRevision
        case revision
        case previousHash
        case payload
        case ext
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard try container.decode(String.self, forKey: .magic) == Self.magic else {
            throw IndexProtocolError.invalidMagic
        }
        self.init(
            messageProtocol: try container.decode(Int.self, forKey: .messageProtocol),
            schema: try container.decode(Int.self, forKey: .schema),
            minReader: try container.decode(Int.self, forKey: .minReader),
            capabilities: Set(try container.decode([String].self, forKey: .capabilities)),
            deviceID: try container.decode(DriveDeviceID.self, forKey: .device),
            deviceSequence: try container.decode(Int64.self, forKey: .deviceSequence),
            baseRevision: try container.decode(Int64.self, forKey: .baseRevision),
            revision: try container.decode(Int64.self, forKey: .revision),
            previousHash: try container.decodeIfPresent(Data.self, forKey: .previousHash),
            payload: try container.decode(IndexPayload.self, forKey: .payload),
            extensionFields: try container.decode([String: JSONValue].self, forKey: .ext)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.magic, forKey: .magic)
        try container.encode(messageProtocol, forKey: .messageProtocol)
        try container.encode(schema, forKey: .schema)
        try container.encode(minReader, forKey: .minReader)
        try container.encode(capabilities.sorted(), forKey: .capabilities)
        try container.encode(deviceID, forKey: .device)
        try container.encode(deviceSequence, forKey: .deviceSequence)
        try container.encode(baseRevision, forKey: .baseRevision)
        try container.encode(revision, forKey: .revision)
        try container.encodeIfPresent(previousHash, forKey: .previousHash)
        try container.encode(payload, forKey: .payload)
        try container.encode(extensionFields, forKey: .ext)
    }
}

// MARK: - JSONValue bridge

extension JSONValue {
    init<T: Encodable>(encoding value: T) throws {
        let data = try JSONEncoder().encode(value)
        self = try JSONDecoder().decode(JSONValue.self, from: data)
    }

    static func decode<T: Decodable>(_ type: T.Type, from value: JSONValue) throws -> T {
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode(type, from: data)
    }
}
