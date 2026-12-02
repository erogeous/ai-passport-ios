import SwiftUI
import PhotosUI
import ImageIO

struct CardProfile: Codable, Equatable {
    var name = ""
    var role = ""
    var useIllustration = false
    var photo: CardPhoto?
    var retainedStyle: String?

    static let badgeDefault = CardProfile(name: "Alex", role: "Maker", useIllustration: true)

    static func read(from data: Data) throws -> CardProfile {
        struct Readback: Decodable {
            let name: String
            let role: String
            let avatar: String?
            let avatarStyle: String?
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let profile = try decoder.decode(Readback.self, from: data)
        let photo = profile.avatar.flatMap { Data(base64Encoded: $0) }.flatMap(CardPhoto.read)
        return CardProfile(name: profile.name, role: profile.role,
                           useIllustration: profile.avatarStyle == "illustration" && photo == nil,
                           photo: photo,
                           retainedStyle: photo == nil ? profile.avatarStyle ?? "illustration" : nil)
    }

    func wireProfile() throws -> WireProfile {
        let name = displayText(name, bytes: 90)
        guard !name.isEmpty else { throw PassportError("请填写姓名。") }
        let initials = displayText(String(name.prefix(2)).uppercased(), bytes: 6)
        return WireProfile(name: name, role: displayText(role, bytes: 90),
                                  initials: initials.isEmpty ? "?" : initials,
                                  avatar: photo?.indexed.base64EncodedString(),
                                  avatarStyle: useIllustration ? "illustration" : nil)
    }

    func snapshot() throws -> PreparedSnapshot {
        let profile = try wireProfile()
        let now = Date()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = passportCalendar()
        formatter.timeZone = passportTimeZone
        formatter.dateFormat = "MM-dd HH:mm"
        var snapshot = PassportSnapshot(synced: formatter.string(from: now),
                                        clockEpoch: Int(now.timeIntervalSince1970),
                                        trips: [], events: [], tasks: [], work: [],
                                        profile: profile, profileOnly: true)
        return PreparedSnapshot(body: try snapshot.encode(), eventCount: 0, tripCount: 0,
                                workCount: 0, omitted: 0, profileOnly: true, includesProfile: true)
    }
}

struct CardPhoto: Codable, Equatable {
    let preview: Data
    let indexed: Data

    static func read(_ indexed: Data) -> CardPhoto? {
        let width: Int
        let height: Int
        switch indexed.count {
        case 64 + 42 * 72 / 2: (width, height) = (42, 72)
        case 64 + 56 * 62 / 2: (width, height) = (56, 62)
        default: return nil
        }
        let source = [UInt8](indexed)
        var rgba = Data()
        rgba.reserveCapacity(width * height * 4)
        for packed in source.dropFirst(64) {
            for index in [packed >> 4, packed & 15] {
                let offset = Int(index) * 4
                rgba.append(contentsOf: [source[offset + 2], source[offset + 1], source[offset], 255])
            }
        }
        guard let provider = CGDataProvider(data: rgba as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let png = UIImage(cgImage: image).pngData() else { return nil }
        return CardPhoto(preview: png, indexed: indexed)
    }

    nonisolated static func make(from data: Data) throws -> CardPhoto {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: 512]
        let width = 42, height = 72
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let photo = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else {
            throw PassportError("无法读取这张头像，请换一张照片。")
        }
        let scale = max(Double(width) / Double(photo.width), Double(height) / Double(photo.height))
        let scaledWidth = Double(photo.width) * scale, scaledHeight = Double(photo.height) * scale
        context.setFillColor(red: 0.90, green: 0.84, blue: 0.76, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(photo, in: CGRect(x: (Double(width) - scaledWidth) / 2,
                                       y: (Double(height) - scaledHeight) / 2,
                                       width: scaledWidth, height: scaledHeight))
        let pixels = (0..<(width * height)).map { i in
            [Int(bytes[i * 4]), Int(bytes[i * 4 + 1]), Int(bytes[i * 4 + 2])]
        }

        var groups = [pixels]
        // Median cut keeps the most variation in the 16 colors supported by the badge.
        for _ in 0..<4 {
            groups = groups.flatMap { group in
                let channel = (0..<3).max { a, b in spread(group, a) < spread(group, b) } ?? 0
                let sorted = group.sorted { $0[channel] < $1[channel] }
                let middle = sorted.count / 2
                return [Array(sorted[..<middle]), Array(sorted[middle...])]
            }
        }
        let palette = groups.map { group in
            (0..<3).map { channel in group.reduce(0) { $0 + $1[channel] } / group.count }
        }
        var indexed = Data(palette.flatMap { [UInt8($0[2]), UInt8($0[1]), UInt8($0[0]), 255] })
        let indices = pixels.map { pixel in
            palette.indices.min { distance(pixel, palette[$0]) < distance(pixel, palette[$1]) } ?? 0
        }
        for i in stride(from: 0, to: indices.count, by: 2) {
            indexed.append(UInt8(indices[i] << 4 | indices[i + 1]))
            for offset in 0..<2 {
                let color = palette[indices[i + offset]]
                for channel in 0..<3 { bytes[(i + offset) * 4 + channel] = UInt8(color[channel]) }
            }
        }
        guard let thumbnail = context.makeImage(), let png = UIImage(cgImage: thumbnail).pngData() else {
            throw PassportError("无法生成头像预览。")
        }
        return CardPhoto(preview: png, indexed: indexed)
    }

    private nonisolated static func spread(_ pixels: [[Int]], _ channel: Int) -> Int {
        let values = pixels.map { $0[channel] }
        return (values.max() ?? 0) - (values.min() ?? 0)
    }

    private nonisolated static func distance(_ a: [Int], _ b: [Int]) -> Int {
        zip(a, b).reduce(0) { total, pair in
            let difference = pair.0 - pair.1
            return total + difference * difference
        }
    }
}

private struct CardPreview: View {
    let profile: CardProfile
    let accent: Color
    private let display = Color(red: 18 / 255, green: 27 / 255, blue: 37 / 255)
    private let dim = Color(red: 151 / 255, green: 197 / 255, blue: 168 / 255)

    var body: some View {
        VStack(spacing: 8) {
            Capsule().fill(Color.black.opacity(0.62))
                .frame(width: 48, height: 9)
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                HStack {
                    Text(Date(), format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
                        .locale(Locale(identifier: "en_GB")))
                        .monospacedDigit()
                    Text(Date().formatted(.dateTime.weekday(.abbreviated).locale(Locale(identifier: "en_US"))))
                        .textCase(.uppercase)
                    Spacer()
                    Circle().fill(accent).frame(width: 6, height: 6)
                }
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(dim)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .accessibilityHidden(true)

                HStack(alignment: .top, spacing: 11) {
                    avatar.frame(width: 76, height: 130)
                    VStack(alignment: .leading, spacing: 7) {
                        let name = displayText(profile.name, bytes: 90)
                        let role = displayText(profile.role, bytes: 90)
                        Text(name.isEmpty ? "姓名" : name)
                            .font(.system(size: 23, weight: .semibold))
                            .foregroundStyle(name.isEmpty ? dim : .white)
                            .lineLimit(2)
                            .minimumScaleFactor(0.65)
                        Text(role.isEmpty ? "岗位" : role)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(role.isEmpty ? dim : accent)
                            .lineLimit(2)
                            .minimumScaleFactor(0.65)
                    }
                    .padding(.top, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 9)

                HStack(spacing: 0) {
                    dockItem("待办", icon: "checkmark.square")
                    dockItem("日历", icon: "calendar")
                    dockItem("学习", icon: "book")
                    dockItem("宠物", icon: "pawprint")
                }
                .padding(.vertical, 8)
                .background(accent.opacity(0.07))
                .accessibilityHidden(true)
            }
            .background(display, in: RoundedRectangle(cornerRadius: 15))
            .clipShape(RoundedRectangle(cornerRadius: 15))
        }
        .padding(10)
        .background(Color(red: 0.13, green: 0.21, blue: 0.24), in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(dim.opacity(0.24)))
        .frame(maxWidth: 236)
    }

    @ViewBuilder private var avatar: some View {
        if let data = profile.photo?.preview, let photo = UIImage(data: data) {
            Image(uiImage: photo).interpolation(.none).resizable().scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .accessibilityLabel("自选头像预览")
        } else if profile.useIllustration || profile.retainedStyle == "illustration" {
            Image("DefaultPortrait").resizable().scaledToFit()
                .accessibilityLabel("默认插画预览")
        } else {
            VStack(spacing: 6) {
                Image(systemName: "person.crop.rectangle").font(.system(size: 24))
                Text("当前头像").font(.caption2)
            }
            .foregroundStyle(dim)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(dim.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel("保留工牌当前头像")
        }
    }

    private func dockItem(_ title: String, icon: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 13))
            Text(title).font(.system(size: 9))
        }
        .foregroundStyle(dim)
        .frame(maxWidth: .infinity)
    }
}

struct ProfileEditor: View {
    private enum Step: Int, CaseIterable {
        case avatar, name, role
        var label: String {
            switch self {
            case .avatar: return "头像"
            case .name: return "姓名"
            case .role: return "岗位"
            }
        }
        var icon: String {
            switch self {
            case .avatar: return "photo"
            case .name: return "person"
            case .role: return "briefcase"
            }
        }
    }

    @Binding var profile: CardProfile
    let saved: CardProfile
    let busy: Bool
    @Binding var loading: Bool
    @State private var step = Step.avatar
    @State private var selection: PhotosPickerItem?
    @State private var error: String?
    private let ink = Color(red: 0.067, green: 0.102, blue: 0.133)
    private let surface = Color(red: 0.101, green: 0.154, blue: 0.183)
    private let accent = Color(red: 0.42, green: 0.94, blue: 0.66)

    var body: some View {
        VStack(spacing: 11) {
            steps
            CardPreview(profile: preview, accent: accent)
            editor
        }
        .frame(maxWidth: .infinity)
        .disabled(busy)
        .task(id: selection) { await loadPhoto() }
        .tint(accent)
    }

    private var preview: CardProfile {
        guard profile.photo == nil, !profile.useIllustration else { return profile }
        var preview = profile
        preview.photo = saved.photo
        preview.retainedStyle = saved.useIllustration ? "illustration" : saved.retainedStyle
        return preview
    }

    private var steps: some View {
        HStack(spacing: 8) {
            ForEach(Step.allCases, id: \.rawValue) { item in
                Button { step = item } label: {
                    Label(item.label, systemImage: item.icon)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(step == item ? ink : .secondary)
                        .background(step == item ? accent : surface, in: RoundedRectangle(cornerRadius: 11))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(step == item ? .isSelected : [])
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 2) {
            switch step {
            case .avatar:
                PhotosPicker(selection: $selection, matching: .images) {
                    Label(loading ? "正在处理照片" : "从相册选照片", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                HStack(spacing: 12) {
                    avatarOption("保留当前头像", selected: profile.photo == nil && !profile.useIllustration, illustration: false)
                    avatarOption("默认插画", selected: profile.useIllustration, illustration: true)
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            case .name:
                field("姓名", text: $profile.name)
            case .role:
                field("岗位（可选）", text: $profile.role)
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 4)
        .background(surface, in: RoundedRectangle(cornerRadius: 14))
    }

    private func avatarOption(_ title: String, selected: Bool, illustration: Bool) -> some View {
        Button {
            profile.useIllustration = illustration
            profile.photo = nil
            selection = nil
            error = nil
        } label: {
            Label(title, systemImage: selected ? "checkmark.circle.fill" : "circle")
                .font(.footnote)
                .frame(minHeight: 44)
        }
        .disabled(loading)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text)
            .font(.title3)
            .frame(minHeight: 46)
            .onChange(of: text.wrappedValue) { _, value in
                if value.utf8.count > 90 {
                    text.wrappedValue = displayText(value, bytes: 90)
                }
            }
    }

    private func loadPhoto() async {
        guard let selection else { return }
        loading = true
        error = nil
        do {
            guard let data = try await selection.loadTransferable(type: Data.self) else {
                throw PassportError("无法读取这张照片。")
            }
            let photo = try CardPhoto.make(from: data)
            guard !Task.isCancelled else { return }
            profile.photo = photo
            profile.useIllustration = false
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        loading = false
    }
}
