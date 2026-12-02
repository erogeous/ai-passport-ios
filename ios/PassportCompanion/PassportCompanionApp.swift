import SwiftUI

@main
struct PassportCompanionApp: App {
    var body: some Scene {
        WindowGroup {
            SyncScreen()
                .preferredColorScheme(.dark)
        }
    }
}

@MainActor
struct SyncScreen: View {
    @StateObject private var schedule = ScheduleStore()
    @StateObject private var link = PassportLink()
    @StateObject private var voice = VoiceInput()
    @Environment(\.scenePhase) private var scenePhase
    @State private var sourceSheet = false
    @AppStorage("passport-profile") private var profileData = Data()
    @State private var profileDraft: CardProfile?
    @State private var pendingProfile: CardProfile?
    @State private var loadingPhoto = false
    @State private var voiceSheet = false
    @State private var reading = false
    @State private var errorMessage: String?

    private let ink = Color(red: 0.067, green: 0.102, blue: 0.133)
    private let surface = Color(red: 0.101, green: 0.154, blue: 0.183)
    private let accent = Color(red: 0.42, green: 0.94, blue: 0.66)
    private let soft = Color(red: 0.66, green: 0.77, blue: 0.74)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    title
                    deviceCard
                    feedback
                    ProfileEditor(profile: Binding(get: { profileDraft ?? savedProfile }, set: { profileDraft = $0 }),
                                  saved: savedProfile, busy: reading || link.busy,
                                  loading: $loadingPhoto)
                    sourceButton
                    action
                }
                .padding(.vertical, 16)
                .padding(.horizontal, 24)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .background(ink.ignoresSafeArea())
            .safeAreaInset(edge: .bottom, spacing: 0) { quickActions }
            .sheet(isPresented: $sourceSheet) { sourcePicker }
            .sheet(isPresented: $voiceSheet) {
                VoiceInputView(voice: voice)
            }
        }
        .tint(accent)
        .onChange(of: link.phase) { _, phase in
            if phase == .saved, let pendingProfile {
                storeProfile(pendingProfile)
            }
            if phase == .saved || phase == .idle { pendingProfile = nil }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, !link.busy, !reading { schedule.refreshAuthorization() }
        }
    }

    private var savedProfile: CardProfile {
        (try? JSONDecoder().decode(CardProfile.self, from: profileData)) ?? .badgeDefault
    }

    private func storeProfile(_ profile: CardProfile) {
        do {
            profileData = try JSONEncoder().encode(profile)
            profileDraft = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func readBadgeProfile() {
        errorMessage = nil
        link.readProfile(storeProfile)
    }

    private var quickActions: some View {
        HStack(spacing: 14) {
            Button {
                voiceSheet = true
            } label: {
                Label("语音输入", systemImage: "mic")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(accent)
            .disabled(reading || link.busy)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Circle().fill(link.isConnected ? accent : soft).frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(link.isConnected ? "蓝牙已连接" : link.phase == .connecting ? "蓝牙连接中" : "蓝牙未连接")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(link.isConnected ? accent : soft)
            }
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .background(surface.ignoresSafeArea(edges: .bottom))
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("随身管家")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text("把今天的日历和待办放进工牌。")
                .font(.subheadline)
                .foregroundStyle(soft)
        }
    }

    private var deviceCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 15) {
                Image(systemName: link.phase == .saved ? "checkmark.seal" : "person.crop.rectangle")
                    .font(.system(size: 29, weight: .medium))
                    .foregroundStyle(accent)
                    .frame(width: 48, height: 48)
                    .background(accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 15))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text("AI Passport").font(.headline)
                    Text(statusText)
                        .font(.subheadline)
                        .foregroundStyle(soft)
                }
                Spacer(minLength: 0)
                if link.phase == .scanning || link.phase == .connecting || link.phase == .pairing || reading {
                    ProgressView().accessibilityLabel("正在处理")
                } else if !link.busy {
                    Button("读取名片", action: readBadgeProfile)
                        .font(.footnote.weight(.semibold))
                        .disabled(loadingPhoto)
                }
            }
            if link.phase == .sending {
                ProgressView(value: link.progress).accessibilityLabel("同步进度")
            }
            if link.phase == .scanning && !link.nearby.isEmpty {
                ForEach(link.nearby) { badge in
                    Button {
                        link.connect(badge.id)
                    } label: {
                        HStack {
                            Text(badge.name).fontWeight(.semibold)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .accessibilityHidden(true)
                        }
                        .padding(13)
                        .background(ink, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("连接这台工牌")
                }
            } else if link.phase == .pairing {
                Text("如果 iPhone 弹出配对窗口，输入工牌上显示的六位码。")
                    .font(.footnote)
                    .foregroundStyle(soft)
            } else if !link.busy {
                Text("在工牌首页长按确定，开启蓝牙同步。")
                    .font(.footnote)
                    .foregroundStyle(soft)
            }
            if link.busy {
                Button("取消连接") { link.cancel() }
                    .font(.footnote.weight(.medium))
            }
        }
        .padding(15)
        .background(surface, in: RoundedRectangle(cornerRadius: 22))
    }

    private var statusText: String {
        if reading { return "正在读取 iPhone 的日历和待办" }
        switch link.phase {
        case .idle: return "准备同步"
        case .scanning: return link.nearby.isEmpty ? "正在寻找工牌" : "选择要连接的工牌"
        case .connecting: return "正在连接工牌"
        case .pairing: return "正在配对"
        case .sending: return "正在发送数据"
        case .saved: return "同步完成"
        }
    }

    private var sourceButton: some View {
        Button {
            if schedule.hasAccess { sourceSheet = true }
            else { authorize(showSources: true) }
        } label: {
            HStack(spacing: 13) {
                Image(systemName: "calendar.badge.checkmark")
                    .foregroundStyle(accent)
                    .font(.title3)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text("同步内容").font(.headline)
                    Text(sourceSummary).font(.subheadline).foregroundStyle(soft)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(soft).accessibilityHidden(true)
            }
            .padding(14)
            .background(surface, in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .disabled(reading || link.busy)
    }

    private var sourceSummary: String {
        guard schedule.hasAccess else { return "选择日历和提醒事项列表" }
        let count = schedule.calendars.filter { schedule.selectedCalendars.contains($0.id) }.count
        let list = schedule.lists.first { $0.id == schedule.selectedList }?.name ?? "选择待办列表"
        return "\(count) 本日历 · \(list)"
    }

    private var action: some View {
        Button(action: synchronize) {
            Text("同步到工牌")
                .font(.headline)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .foregroundStyle(ink)
        .disabled(reading || link.busy || loadingPhoto)
    }

    @ViewBuilder
    private var feedback: some View {
        if let message = errorMessage ?? link.message {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(link.phase == .saved ? accent : soft)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(link.phase == .saved ? .updatesFrequently : [])
        }
    }

    private var sourcePicker: some View {
        NavigationStack {
            List {
                Section("日历") {
                    ForEach(schedule.calendars) { source in
                        Toggle(isOn: Binding(
                            get: { schedule.selectedCalendars.contains(source.id) },
                            set: { enabled in
                                if enabled { schedule.selectedCalendars.insert(source.id) }
                                else { schedule.selectedCalendars.remove(source.id) }
                            }
                        )) {
                            VStack(alignment: .leading) {
                                Text(source.name)
                                if !source.account.isEmpty {
                                    Text(source.account).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                Section("待办") {
                    Picker("提醒事项列表", selection: $schedule.selectedList) {
                        Text("请选择").tag("")
                        ForEach(schedule.lists) { source in
                            Text(source.name + (source.account.isEmpty ? "" : " · " + source.account)).tag(source.id)
                        }
                    }
                }
            }
            .navigationTitle("同步内容")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { sourceSheet = false }
                }
            }
        }
    }

    private func authorize(showSources: Bool) {
        errorMessage = nil
        reading = true
        Task {
            do {
                try await schedule.authorize()
                reading = false
                if showSources || schedule.selectedList.isEmpty { sourceSheet = true }
                else { synchronize() }
            } catch {
                reading = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private func synchronize() {
        errorMessage = nil
        let draft = profileDraft.flatMap { $0 == savedProfile ? nil : $0 }
        if !schedule.hasAccess && draft == nil {
            authorize(showSources: false)
            return
        }
        if schedule.hasAccess && schedule.selectedList.isEmpty {
            sourceSheet = true
            return
        }
        reading = true
        Task {
            defer { reading = false }
            do {
                var outgoing = draft
                if outgoing?.photo == savedProfile.photo && outgoing?.useIllustration == savedProfile.useIllustration {
                    outgoing?.photo = nil
                    outgoing?.useIllustration = false
                }
                let snapshot: PreparedSnapshot
                if schedule.hasAccess {
                    snapshot = try await schedule.prepare(profile: outgoing?.wireProfile())
                } else if let outgoing {
                    snapshot = try outgoing.snapshot()
                } else {
                    return
                }
                var confirmed = draft
                if confirmed?.photo == nil && confirmed?.useIllustration == false {
                    confirmed?.photo = savedProfile.photo
                    confirmed?.retainedStyle = savedProfile.useIllustration ? "illustration" : savedProfile.retainedStyle
                }
                pendingProfile = confirmed
                link.begin(snapshot)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
