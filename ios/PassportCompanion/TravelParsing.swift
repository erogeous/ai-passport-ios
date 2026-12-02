import EventKit
import Foundation

private let railway = #"(?<![A-Z0-9])(?:[GDCZTKYS]\d{1,5}(?:次)?|\d{4}次)(?![A-Z0-9])"#
private let airline = #"(?<![A-Z0-9])[A-Z0-9]{2} ?\d{3,4}(?![A-Z0-9])"#

private func groups(_ pattern: String, in value: String) -> [[String]] {
    guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
    return expression.matches(in: value, range: NSRange(value.startIndex..., in: value)).map { match in
        (0..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: value).map { String(value[$0]) } ?? ""
        }
    }
}

private func field(_ keys: String, in text: String) -> String {
    let pattern = "(?im)^[ \t]*(?:\(keys))(?:[ \t]*[:：][ \t]*|[ \t]+)([^\\n，,；;]+)"
    return groups(pattern, in: text).first?[1].trimmingCharacters(in: .whitespaces) ?? ""
}

func travel(from event: EKEvent, start: Date, end: Date, calendar: Calendar,
            format: DateFormatter) -> Travel? {
    let title = (event.title ?? "").precomposedStringWithCompatibilityMapping
    let location = (event.location ?? "").precomposedStringWithCompatibilityMapping
    let details = (event.notes ?? "").precomposedStringWithCompatibilityMapping
    let text = [title, details, location].joined(separator: "\n")
    if !groups("已取消|航班取消|取消航班|行程取消", in: title).isEmpty { return nil }

    let trainField = field("车次", in: text)
    let flightField = field("航班编号|航班号|航班|Flight(?: number)?", in: text)
    let trainCodes = groups(railway, in: (trainField.isEmpty ? title : trainField).uppercased())
    let train = !trainField.isEmpty || (flightField.isEmpty && !trainCodes.isEmpty)
    let hits = train ? trainCodes : groups(airline, in: (flightField.isEmpty ? title : flightField).uppercased())
    let codes = Set(hits.map { $0[0].replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "次", with: "") }
        .filter { train || $0.contains(where: \.isLetter) })
    guard codes.count == 1, let number = codes.first else { return nil }

    var origin = field("出发机场|起飞机场|出发车站|出发站|出发地|起点|出发", in: text)
    var destination = field("到达机场|抵达机场|到达车站|到达站|目的地|终点|到达", in: text)
    let place = #"(?:[\u3400-\u9fff]{2,24}(?:机场|站)(?:\s*T\d+[A-Z]?)?|[A-Z]{3})"#
    let route = "(\(place))\\s*(?:[-—–→]+|至|到|[Tt]o)\\s*(\(place))"
    for line in [title, location] + details.components(separatedBy: .newlines) {
        guard let pair = groups(route, in: line).first else { continue }
        if origin.isEmpty { origin = pair[1] }
        if destination.isEmpty { destination = pair[2] }
        break
    }
    if origin.isEmpty, !groups("^\(place)$", in: location).isEmpty { origin = location }
    if !train && flightField.isEmpty && origin.isEmpty && destination.isEmpty
        && groups("(?i)航旅|航班|航空|机场|起飞|Flight|Airport", in: text).isEmpty
        && title.trimmingCharacters(in: .whitespaces).uppercased() != number { return nil }

    var departure = start
    if event.isAllDay {
        let value = field("计划起飞时间|起飞时间|发车时间|开车时间|出发时间", in: text)
        guard let time = groups(#"(\d{1,2}):(\d{2})"#, in: value).first,
              let hour = Int(time[1]), let minute = Int(time[2]), hour < 24, minute < 60,
              let actual = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: start) else { return nil }
        departure = actual
    }

    var seat = field("座位号|座位|席位号|席位|Seat", in: text)
    let carriage = field("车厢号|车厢", in: text)
    if train && !carriage.isEmpty {
        seat = carriage + (carriage.contains("车") ? "" : "车") + " " + seat
    }
    let minuteEpoch = Int(departure.timeIntervalSince1970) / 60 * 60
    let hasArrival = !event.isAllDay && end > departure && field("到达时间", in: text) != "待确认"
    return Travel(kind: train ? "train" : "flight", number: number,
                  origin: origin.isEmpty ? "待确认" : displayText(origin, bytes: 108),
                  destination: destination.isEmpty ? "待确认" : displayText(destination, bytes: 108),
                  depart: format.string(from: departure), arrive: hasArrival ? format.string(from: end) : "",
                  seat: displayText(seat, bytes: 72), departEpoch: minuteEpoch)
}
