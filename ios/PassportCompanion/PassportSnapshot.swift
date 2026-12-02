import Foundation

struct PassportError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

let passportTimeZone = TimeZone(secondsFromGMT: 8 * 3600)!

func passportCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = passportTimeZone
    return calendar
}

func displayText(_ input: String?, bytes: Int) -> String {
    let source = (input ?? "").precomposedStringWithCanonicalMapping
    let flat = source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    var result = ""
    var used = 0
    for character in flat {
        let printable = character.unicodeScalars.allSatisfy {
            $0.value <= 0xffff && !CharacterSet.controlCharacters.contains($0)
        }
        let part = printable ? String(character) : "?"
        let length = part.utf8.count
        guard used + length <= bytes else { break }
        result += part
        used += length
    }
    return result
}

struct Appointment: Codable, Hashable {
    var title: String
    var startEpoch: Int
    var endEpoch: Int
    var allDay: Bool
    var location: String
}

struct Travel: Codable, Hashable {
    var kind: String
    var number: String
    var origin: String
    var destination: String
    var depart: String
    var arrive: String
    var seat: String
    var departEpoch: Int

    var key: String { "\(kind)|\(number)|\(departEpoch)" }
}

struct WorkItem: Codable {
    var title: String
    var dueEpoch: Int?
}

struct TodayTask: Codable {
    var title: String
    var dueEpoch: Int
}

struct WireProfile: Encodable {
    let name: String
    let role: String
    let intro = ""
    let initials: String
    let avatar: String?
    let avatarStyle: String?
}

struct PassportSnapshot: Encodable {
    let version = 1
    let review = 0
    let notes: [String] = []
    var synced: String
    var clockEpoch: Int
    var trips: [Travel]
    var events: [Appointment]
    var tasks: [TodayTask]
    var work: [WorkItem]
    var profile: WireProfile? = nil
    var profileOnly: Bool? = nil

    mutating func encode() throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(self)
        let limit = 6144
        while data.count > limit {
            if let event = events.last, event.startEpoch > clockEpoch {
                events.removeLast()
            } else if work.count > tasks.count {
                work.removeLast()
            } else if !events.isEmpty {
                events.removeLast()
            } else if !trips.isEmpty {
                trips.removeLast()
            } else {
                throw PassportError("同步内容超过工牌容量。请选择更少的日历后重试。")
            }
            data = try encoder.encode(self)
        }
        return data
    }
}

struct PreparedSnapshot {
    let body: Data
    let eventCount: Int
    let tripCount: Int
    let workCount: Int
    let omitted: Int
    var profileOnly = false
    var includesProfile = false

    var crc: UInt32 {
        var accumulator = UInt32.max
        for byte in body {
            accumulator ^= UInt32(byte)
            for _ in 0..<8 {
                let low = accumulator & 1
                accumulator = (accumulator >> 1) ^ (low == 1 ? 0xedb88320 : 0)
            }
        }
        return ~accumulator
    }

    var frame: Data {
        var wire = Data(String(format: "PASSPORT/1 %d %08x\n", body.count, crc).utf8)
        wire.append(body)
        return wire
    }

    var expectedReply: String { String(format: "OK %08x", crc) }
}
