import Domain
import Foundation
import SharedContracts
import Testing

struct LoggingTests {
    @Test func levelsAreOrdered() {
        #expect(LogLevel.debug < .info)
        #expect(LogLevel.info < .notice)
        #expect(LogLevel.notice < .error)
        #expect(LogLevel.error < .fault)
    }

    @Test func settingsPersist() throws {
        let suite = "logging-tests-\(ULID.generate().description)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        LogSettings.set(.debug, in: defaults)
        #expect(LogSettings.currentLevel(in: defaults) == .debug)

        LogSettings.set(.fault, in: defaults)
        #expect(LogSettings.currentLevel(in: defaults) == .fault)
    }

    @Test func fileSinkRespectsMinimumLevel() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("logs-\(ULID.generate().description)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let sink = try FileLogSink(configuration: .init(directory: directory, minimumLevel: .error))

        sink.append(level: .debug, category: "test", message: "debug line")
        sink.append(level: .info, category: "test", message: "info line")
        sink.append(level: .error, category: "test", message: "error line")
        sink.flush()

        let content = try String(contentsOf: sink.currentLogURL, encoding: .utf8)
        #expect(!content.contains("debug line"))
        #expect(!content.contains("info line"))
        #expect(content.contains("error line"))
    }

    @Test func fileSinkRotatesBoundedFiles() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("logs-\(ULID.generate().description)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let sink = try FileLogSink(
            configuration: .init(
                directory: directory, maxFileSize: 512, maxArchivedFiles: 2, minimumLevel: .debug
            )
        )

        for index in 0..<40 {
            sink.append(
                level: .info, category: "test",
                message: "line \(index) \(String(repeating: "x", count: 40))"
            )
        }
        sink.flush()

        #expect(FileManager.default.fileExists(atPath: sink.currentLogURL.appendingPathExtension("1").path))
        let attributes = try FileManager.default.attributesOfItem(atPath: sink.currentLogURL.path)
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        #expect(size <= 512 + 200)
    }

    @Test func opaqueIDsAreStableAndHideTheValue() {
        let ulid = ULID.generate()
        let opaque = LogRedaction.opaqueID(ulid)
        #expect(opaque.count == 8)
        #expect(!opaque.contains(ulid.description))
        #expect(opaque == LogRedaction.opaqueID(ulid))
        #expect(opaque != LogRedaction.opaqueID(ULID.generate()))
    }
}
