import Foundation
@testable import Playback

struct LegacyEmptyQueuePayload: Codable, Sendable {
    let items: [CursorAnyJSON]
    let currentIndex: Int?
    let repeatMode: RepeatMode
    let shuffleState: ShuffleState
}

struct FutureQueuePayload: Codable, Sendable {
    let version: Int
    let items: [CursorAnyJSON]
    let currentIndex: Int?
    let repeatMode: RepeatMode
    let shuffleState: ShuffleState
}

enum CursorTestError: Error {
    case unexpectedShape
}

enum CursorAnyJSON: Codable, Sendable {
    case object([String: Self])
    case array([Self])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: any Swift.Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([Self].self) {
            self = .array(value)
        } else {
            self = try .object(container.decode([String: Self].self))
        }
    }

    func encode(to encoder: any Swift.Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .object(value):
            try container.encode(value)

        case let .array(value):
            try container.encode(value)

        case let .string(value):
            try container.encode(value)

        case let .number(value):
            try container.encode(value)

        case let .bool(value):
            try container.encode(value)

        case .null:
            try container.encodeNil()
        }
    }
}
