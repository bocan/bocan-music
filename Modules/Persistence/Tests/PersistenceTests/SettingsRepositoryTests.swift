import Foundation
import Testing
@testable import Persistence

@Suite("SettingsRepository")
struct SettingsRepositoryTests {
    private func makeDB() async throws -> Database {
        try await Database(location: .inMemory)
    }

    @Test("set and get round-trip codable value")
    func roundTrip() async throws {
        let db = try await makeDB()
        let repo = SettingsRepository(database: db)
        try await repo.set(42, for: "answer")
        let value = try await repo.get(Int.self, for: "answer")
        #expect(value == 42)
    }

    @Test("set overwrites previous value")
    func overwrite() async throws {
        let db = try await makeDB()
        let repo = SettingsRepository(database: db)
        try await repo.set("first", for: "k")
        try await repo.set("second", for: "k")
        #expect(try await repo.get(String.self, for: "k") == "second")
    }

    @Test("get returns nil for missing key")
    func missing() async throws {
        let db = try await makeDB()
        let repo = SettingsRepository(database: db)
        #expect(try await repo.get(Int.self, for: "missing") == nil)
    }

    @Test("remove deletes value")
    func removeKey() async throws {
        let db = try await makeDB()
        let repo = SettingsRepository(database: db)
        try await repo.set("v", for: "k")
        try await repo.remove(key: "k")
        #expect(try await repo.get(String.self, for: "k") == nil)
    }

    @Test("set removing keys replaces one value and deletes companions atomically")
    func setRemovingKeys() async throws {
        let db = try await makeDB()
        let repo = SettingsRepository(database: db)
        try await repo.set("old", for: "companion")
        try await repo.set("old-payload", for: "payload")

        try await repo.set("new-payload", for: "payload", removingKeys: ["companion"])

        #expect(try await repo.get(String.self, for: "payload") == "new-payload")
        #expect(try await repo.get(String.self, for: "companion") == nil)
    }

    @Test("remove keys deletes every listed setting")
    func removeKeys() async throws {
        let db = try await makeDB()
        let repo = SettingsRepository(database: db)
        try await repo.set(1, for: "a")
        try await repo.set(2, for: "b")
        try await repo.set(3, for: "keep")

        try await repo.remove(keys: ["a", "b"])

        #expect(try await repo.get(Int.self, for: "a") == nil)
        #expect(try await repo.get(Int.self, for: "b") == nil)
        #expect(try await repo.get(Int.self, for: "keep") == 3)
    }

    @Test("set struct round-trip")
    func setStruct() async throws {
        struct Payload: Codable, Sendable, Equatable {
            let n: Int
            let s: String
        }
        let db = try await makeDB()
        let repo = SettingsRepository(database: db)
        try await repo.set(Payload(n: 7, s: "hi"), for: "payload")
        let loaded = try await repo.get(Payload.self, for: "payload")
        #expect(loaded == Payload(n: 7, s: "hi"))
    }
}
