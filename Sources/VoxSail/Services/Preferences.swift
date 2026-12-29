import Foundation
import MacBridge
import SailCore

extension ModelSettings {
    var isOperatorAPI:Bool {
        (try? plannerScope()) != nil
    }
    static var unconfiguredAPI:Self {
        var settings = LivePlannerAPI.operatorSettings()
        settings.enabled = false
        return settings
    }
}

struct Preferences: Codable {
    var mode: DriveMode = .review
    var pace: Pace = .regular
    private var reports: ReportPolicy?
    private var timingHistory: Int?
    var diagnosticRetention: LatencyRetention {
        get { timingHistory.flatMap(LatencyRetention.init(rawValue:)) ?? .threeDays }
        set { timingHistory = newValue.rawValue }
    }
    var reporting: ReportPolicy {
        get { (reports ?? ReportPolicy()).normalized }
        set { reports = newValue.normalized }
    }
    private var flowSettings: Cadence?
    var flow: Cadence {
        get { (flowSettings ?? Cadence()).normalized }
        set { flowSettings = newValue.normalized }
    }
    var shortcuts: ShortcutFamily = .standard
    var enabledKeys = true
    var selectedDisplay: UInt32?
    var guideOnly:Bool?
    var guideVideo:Bool?
    var privateOptions: DuplexOptions?
    var keepPictures = true
    var steps = 40
    // Older versions always wrote their default (16). Preserve custom
    // limits, and distinguish an explicit 16 on all future launches.
    var requests = 16
    private var taskLimitEnabled: Bool?
    var limitsTaskRequests: Bool {
        get { taskLimitEnabled ?? (requests != 16) }
        set { taskLimitEnabled = newValue }
    }
    var preferPlanner = false
    var model = ModelSettings.unconfiguredAPI
    var unifiedAPI:Bool?
    var realtimeAPI: LiveAPI?
    var realtime: LiveAPI { realtimeAPI ?? LiveAPI() }
    // Kept local and independent of the model, endpoint and API credentials.
    // Sessions saved before this option existed use the system stack.
    private var liveTransport: String?
    var callTransport: CallTransport {
        get { liveTransport.flatMap(CallTransport.init(rawValue:)) ?? .system }
        set { liveTransport = newValue.rawValue }
    }
    var chosePlanner: Bool?
    var preferredSearch: String?
    var searchProvider: BrowserSearch.Provider {
        get { BrowserSearch.Provider(rawValue: preferredSearch ?? "") ?? .bing }
        set { preferredSearch = newValue.rawValue }
    }
    var microphoneID: String?
    var language = "zh-CN"
    var wake = "桌面助手"
    private var voiceExitPhrases: VoiceCommandAliases?
    var voiceAliases: VoiceCommandAliases {
        get { voiceExitPhrases ?? .init() }
        set { voiceExitPhrases = newValue.entries.isEmpty ? nil : newValue }
    }
    private var localMode: LocalVoiceMode?
    var localVoice: LocalVoiceMode {
        get { localMode ?? .system }
        set {
            localMode = newValue
            if newValue != .system { allowCloudSpeech = false }
        }
    }
    var silence = 1.1
    var allowCloudSpeech = false
    var speechLookahead: Bool?
    var previewWords: Bool {
        get { speechLookahead ?? false }
        set { speechLookahead = newValue }
    }
    var speechService: OnlineVoice?
    var reservedScreenMinutes: Int?
    var screenMinutes: Int {
        get { reservedScreenMinutes ?? 5 }
        set { reservedScreenMinutes = newValue }
    }
    struct OnlineVoice: Codable {
        var enabled = false
        var minutes = 10
        var provider: VoiceService?
        var service: VoiceService { provider ?? .openAI }
    }
    var online: OnlineVoice {
        get { speechService ?? OnlineVoice() }
        set { speechService = newValue }
    }
    var vocabulary = ""
    var voiceReply = false
    var showIndicators = true
    var enableTracking: Bool?
    var followMarks: Bool {
        get { enableTracking ?? true }
        set { enableTracking = newValue }
    }

    var listening: ListeningPolicy {
        var choice = ListeningPolicy(
            language: language, wake: wake, silence: silence, appleNetwork: allowCloudSpeech && localVoice == .system,
            hints: vocabulary.components(separatedBy: CharacterSet(charactersIn: "，,、\n")))
        choice.decoder = localVoice
        return choice
    }
    var navigation: NavigationPolicy {
        var policy = NavigationPolicy(
            mode: mode, pace: pace, steps: steps, requests: limitsTaskRequests ? requests : .max, displayID: selectedDisplay,
            preferPlanner: preferPlanner, keepPictures: keepPictures, followMarks: followMarks,
            boundary: Boundary(reserved: enabledKeys ? shortcuts.all : []))
        policy.stepReview = .selectedMode
        policy.cadence = flow
        policy.localIntents = true
        policy.searchProvider = searchProvider
        return policy
    }

    private static let name = "voxsail.user.v1"
    static func load(from defaults: UserDefaults = .standard) -> Preferences {
        guard let bytes = defaults.data(forKey: name),
            var value = try? JSONDecoder().decode(Self.self, from: bytes)
        else { return Preferences() }
        value.taskLimitEnabled = value.limitsTaskRequests
        if value.unifiedAPI != true || !value.model.isOperatorAPI || (try? value.realtime.scope()) == nil {
            value.realtimeAPI = nil
            // Switching destinations must never forward old credentials or enable sharing.
            var fresh = ModelSettings.unconfiguredAPI
            if value.model.enabled {
                fresh.dailyLimit = value.model.dailyLimit
                fresh.totalLimit = value.model.totalLimit
                fresh.allowance = value.model.allowance
            }
            value.model = fresh
            if value.guideOnly == nil, let previous = value.privateOptions {
                value.guideOnly = !previous.tasks || !previous.video
                value.guideVideo = previous.video
            }
            value.unifiedAPI = false
            value.preferPlanner = false
        }
        // Only the untouched official Terra preset. An explicit opt-out is
        // recorded as zero, so it survives all subsequent launches.
        if value.unifiedAPI == true, value.model.officialAPI, value.model.acceptsSocket,
           value.model.model == LivePlannerAPI.model, value.model.tuning.first == .low,
           value.model.tuning.subsequent == .none, value.model.tuning.secondAttemptMS == nil,
           value.model.tuning.warmQuick == nil, !value.model.tuning.socket {
            let session = LivePlannerAPI.operatorSettings().tuning
            value.model.tuning.socket = session.socket
            value.model.tuning.liveBackup = session.liveBackup
            value.model.tuning.first = session.first
            value.model.tuning.warmQuick = session.warmQuick
        }
        if let duration = value.privateOptions?.duration, ![0,30,60,120,180,300].contains(duration) {
            value.privateOptions?.duration = 0
        }
        return value
    }
    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.name)
    }
}
/// User choices only. Credentials and active call state are not part of these settings.
struct DuplexOptions: Codable, Equatable {
    var video = true
    var screen: UInt32?
    var tasks = true
    var spell = true
    var spokenReview: Bool?
    var allowSpokenReview: Bool {
        get { spokenReview == true }
        set { spokenReview = newValue }
    }
    var compatibility = false
    var duration = 0
}

enum Destination: String, CaseIterable, Identifiable, Hashable {
    case home, practice, live, journal, voice, model, access
    private static let location = "voxsail.dashboard.page"
    static func restored(from defaults: UserDefaults = .standard) -> Self {
        let saved = defaults.string(forKey:location).flatMap(Self.init(rawValue:))
        return saved == .home || saved == .practice ? .live : (saved ?? .live)
    }
    func remember(in defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.location)
    }
    var id: Self { self }
    var title: String {
        switch self {
        case .home: return "指令台"
        case .practice: return "离线练习"
        case .live: return "实时对话"
        case .journal: return "会话记录"
        case .voice: return "语音与快捷键"
        case .model: return "模型与用量"
        case .access: return "系统权限"
        }
    }
    var icon: String {
        switch self {
        case .home: return "waveform"
        case .practice: return "rectangle.on.rectangle.angled"
        case .live: return "rectangle.inset.filled.and.person.filled"
        case .journal: return "clock.arrow.circlepath"
        case .voice: return "mic"
        case .model: return "square.stack.3d.up"
        case .access: return "hand.raised"
        }
    }
}
