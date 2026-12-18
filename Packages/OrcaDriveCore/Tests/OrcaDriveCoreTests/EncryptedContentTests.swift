import ApplicationServices
import CryptoEngine
import Domain
import Foundation
import IndexStore
import Testing
import TransferEngine

@testable import TelegramCore

struct EncryptedContentTests {
    private let peer = PeerIdentity(peerID: RemotePeerID(rawValue: 100))
    private let plaintext = Data((0..<2500).map { UInt8($0 % 251) })
    private let passphrase = "correct horse battery staple"

    private func makeEncryptedItem(
        repository: InMemoryIndexRepository,
        transport: InMemoryTelegramTransport
    ) async throws -> DriveItem {
        let key = try KeyEnvelope.generateDataEncryptionKey()
        let envelope = try KeyEnvelope.wrap(
            key: key, passphrase: passphrase, iterations: PBKDF2.minimumIterations
        )
        let envelopeData = try JSONEncoder().encode(envelope)
        let encrypted = try V2FileEncryptor.encrypt(
            plaintext, chunkSize: 1024, dataKey: key, keyEnvelope: envelope
        )

        let parts = try await PartUploader(transport: transport).upload(
            encrypted, peer: peer, fileName: "enc.bin", planner: try PartPlanner(maxPartSize: 700)
        )
        let item = DriveItem(
            kind: .file,
            name: "enc.bin",
            logicalSize: Int64(plaintext.count),
            contentVersion: VersionToken(rawValue: 1),
            metadataVersion: VersionToken(rawValue: 1),
            remoteParts: parts,
            encryption: EncryptionDescriptor(
                format: .v2AEAD,
                formatVersion: 2,
                wrappedKeyEnvelope: envelopeData
            )
        )
        try await repository.upsert(item)
        return item
    }

    private func makeUseCase(
        repository: InMemoryIndexRepository,
        transport: InMemoryTelegramTransport,
        keyProvider: (any ContentKeyProviding)?,
        maxPartSize: Int64 = 512
    ) async throws -> FileUseCase {
        let rootID = DriveItemID()
        try await repository.upsert(
            DriveItem(
                id: rootID, kind: .directory, name: "Root",
                contentVersion: VersionToken(rawValue: 0), metadataVersion: VersionToken(rawValue: 0)
            )
        )
        return FileUseCase(
            repository: repository,
            journal: repository,
            remoteIndex: InMemoryRemoteIndexStore(),
            transport: transport,
            planner: try PartPlanner(maxPartSize: maxPartSize),
            rootItemID: rootID,
            rootPeer: peer,
            payloadBuilder: OpaqueJSONIndexBuilder(),
            keyProvider: keyProvider
        )
    }

    @Test func encryptedUploadRoundTripsThroughRanges() async throws {
        let repository = InMemoryIndexRepository()
        let transport = InMemoryTelegramTransport()
        let useCase = try await makeUseCase(
            repository: repository,
            transport: transport,
            keyProvider: PassphraseKeyProvider(passphrase: passphrase),
            maxPartSize: 700
        )

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(ULID.generate().description)
        try plaintext.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let item = try await useCase.createEncryptedFile(
            name: "secret.bin", sourceURL: url, passphrase: passphrase, chunkSize: 1024
        )

        #expect(item.logicalSize == Int64(plaintext.count))
        #expect(item.encryption?.format == .v2AEAD)
        #expect(item.contentHash == ContentHash.sha256(of: plaintext))
        let ciphertextSize = item.remoteParts.reduce(Int64(0)) { $0 + $1.logicalSize }
        #expect(ciphertextSize > Int64(plaintext.count))
        #expect(item.remoteParts.count > 1)

        for (offset, length) in [(0, 10), (1000, 100), (2040, 20), (2490, 10)] {
            let range = try ByteRange(offset: Int64(offset), length: Int64(length))
            #expect(
                try await useCase.fetchRange(itemID: item.id, range: range)
                    == plaintext.subdata(in: offset..<(offset + length))
            )
        }

        // Stored remote bytes are ciphertext, not plaintext.
        let firstPart = try #require(item.remoteParts.first)
        let remotePrefix = try await transport.downloadRange(
            DownloadRangeRequest(
                peer: firstPart.peer,
                messageID: firstPart.messageID,
                range: try ByteRange(offset: 0, length: 16)
            )
        )
        #expect(remotePrefix != plaintext.prefix(16))
    }

    @Test func readsPlaintextRangesFromEncryptedItem() async throws {
        let repository = InMemoryIndexRepository()
        let transport = InMemoryTelegramTransport()
        let item = try await makeEncryptedItem(repository: repository, transport: transport)
        let useCase = try await makeUseCase(
            repository: repository, transport: transport,
            keyProvider: PassphraseKeyProvider(passphrase: passphrase)
        )

        let offsets: [Int64] = [0, 1, 1023, 1024, 1025, 2047, 2048, 2499]
        for offset in offsets {
            for length in [Int64(0), 1, 2, 1024] where offset + length <= Int64(plaintext.count) {
                let range = try ByteRange(offset: offset, length: length)
                let expected = plaintext.subdata(in: Int(offset)..<Int(offset + length))
                #expect(try await useCase.fetchRange(itemID: item.id, range: range) == expected)
            }
            let rest = try ByteRange(offset: offset, length: Int64(plaintext.count) - offset)
            #expect(
                try await useCase.fetchRange(itemID: item.id, range: rest)
                    == plaintext.subdata(in: Int(offset)..<plaintext.count)
            )
        }
    }

    @Test func wrongPassphraseFails() async throws {
        let repository = InMemoryIndexRepository()
        let transport = InMemoryTelegramTransport()
        let item = try await makeEncryptedItem(repository: repository, transport: transport)
        let useCase = try await makeUseCase(
            repository: repository, transport: transport,
            keyProvider: PassphraseKeyProvider(passphrase: "wrong")
        )

        do {
            _ = try await useCase.fetchRange(itemID: item.id, range: try ByteRange(offset: 0, length: 10))
            Issue.record("Expected cryptoAuthenticationFailed")
        } catch let error as DriveError {
            #expect(error == .cryptoAuthenticationFailed)
        }
    }

    @Test func missingKeyProviderIsRejected() async throws {
        let repository = InMemoryIndexRepository()
        let transport = InMemoryTelegramTransport()
        let item = try await makeEncryptedItem(repository: repository, transport: transport)
        let useCase = try await makeUseCase(repository: repository, transport: transport, keyProvider: nil)

        do {
            _ = try await useCase.fetchRange(itemID: item.id, range: try ByteRange(offset: 0, length: 10))
            Issue.record("Expected operationNotSupported")
        } catch let error as DriveError {
            #expect(error == .operationNotSupported)
        }
    }

    @Test func legacyEncryptedPartIsNeverReturnedAsContent() async throws {
        let repository = InMemoryIndexRepository()
        let transport = InMemoryTelegramTransport()
        let item = DriveItem(
            kind: .file,
            name: "legacy.bin",
            logicalSize: 10,
            contentVersion: VersionToken(rawValue: 1),
            metadataVersion: VersionToken(rawValue: 1),
            remoteParts: [
                RemotePart(
                    partIndex: 0, logicalOffset: 0, logicalSize: 10,
                    peer: peer, messageID: RemoteMessageID(rawValue: 1),
                    ctrEncryptionIV: "AAAA"
                )
            ]
        )
        try await repository.upsert(item)
        let useCase = try await makeUseCase(repository: repository, transport: transport, keyProvider: nil)

        do {
            _ = try await useCase.fetchRange(itemID: item.id, range: try ByteRange(offset: 0, length: 10))
            Issue.record("Expected unsupportedFormat")
        } catch let error as DriveError {
            #expect(error == .unsupportedFormat)
        }
    }
}
