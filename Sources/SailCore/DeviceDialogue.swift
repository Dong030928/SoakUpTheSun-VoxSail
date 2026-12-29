import Foundation

/// A status inquiry, a request for the operating system's consent sheet, and a
/// request to examine a frame have different effects. No model can grant access.
public enum LocalPermission: String, Identifiable, CaseIterable, Sendable {
    case mic, speech, capture, accessibility, listen
    public var id: Self { self }
    public var title: String {
        switch self {
        case .mic: return "麦克风"
        case .speech: return "语音识别"
        case .capture: return "屏幕与系统录音"
        case .accessibility: return "辅助功能"
        case .listen: return "输入监控"
        }
    }
    public static let desktop: [Self] = [.capture, .accessibility, .listen]
    public static func mask(_ grants: Set<Self>) -> Int {
        allCases.enumerated().reduce(0) { $0 | (grants.contains($1.element) ? (1 << $1.offset) : 0) }
    }
}

public struct DeviceDialogue: Sendable {
    public typealias Right = LocalPermission
    public enum Request: Equatable, Sendable {
        case status([Right])
        case request([Right])
        case look
    }
    private var previous: [Right] = []
    private var expires: Double = 0
    public init() {}
    public mutating func remember(_ rights: [Right], now: Double = ProcessInfo.processInfo.systemUptime) {
        previous = rights
        expires = now + 75
    }
    public mutating func endTopic() { previous = []; expires = 0 }

    public func interpret(_ words: String, now: Double = ProcessInfo.processInfo.systemUptime) -> Request? {
        guard !words.isEmpty, words.count <= 112, !words.contains(where:\.isNewline),
              !LocalIntent.isAsideOrRefusal(words),
              !words.hasAny(["「","」","“","”","\"","‘","’"]) else { return nil }
        let s = words.normalized.components(separatedBy:.punctuationCharacters).joined()
        guard !s.hasAny(["转述","他让我说","她让我说","他说","她说","比如","如果","假设","举例","说的是","复制","写下","填入","输入这",
                         "粘贴","帮我搜","搜索","上网查","发给","告诉他","给别的","其他应用","给它","给他","给她",
                         "然后","顺便","并且帮","别申请","不申请","不要申请","取消授权","关闭权限","撤销","拒绝"]) else { return nil }
        let screen = s.hasAny(["看屏","读屏","录屏","屏幕","显示器","画面","桌面","当前窗口","这个窗口","这个页面","这一页","当前页面","这个界面","这个按钮","这个报错"])
        let mic = s.hasAny(["麦克风","话筒","听到我","听得见我","听见我","听不见我","听不到我"])
        let speech = s.hasAny(["听写","语音识别","转写","语音转文字"])
        let control = s.hasAny(["操作电脑","控制电脑","操作我的电脑","控制我的电脑","控制鼠标","操作权限","控制权限","操作屏幕","控制屏幕","操控电脑"])
        let authorization = s.hasAny(["权限","授权","准许","开通","申请","允许","许可"])
        let question = s.hasAny(["能不能","能否","能看","可以看","能听","可以听","有没","看得到","看不到","看见","看不见","听得","听见","听到","听不","为什么","怎么","开了","开着","状态","可用","正常","授权","权限","可以操作","能操作","能控制"])
        let action = s.hasAny(["点击","点一下","移动到","滚动","向下滑","打字","按下","按住","拖到","填写","写入","发送","删除","勾选","选择","启动应用"])
        if !authorization && !action && screen && s.hasAny(["看看","看一下","瞧一眼","描述","读一下","念一下","读出","显示了","上有","有什么","有啥","是什么","在哪","哪里","什么字","什么内容","什么软件","什么应用","什么东西","什么问题","做什么","在干嘛","看到了什么","看到什么","啥意思","是什么意思","分析","总结","识别一下","介绍一下"]) {
            return .look
        }
        guard !action || authorization && control else { return nil }
        guard !s.hasAny(["打开浏览器","网页","网站","微信","第三方","插件","相机","摄像头","定位","相册","通讯录","浏览器","safari","chrome","其它软件","其他软件"]) else { return nil }
        var subjects = [Right]()
        if screen { subjects.append(.capture) }
        if s.contains("辅助功能") || control { subjects.append(.accessibility) }
        if s.contains("输入监控") || control { subjects.append(.listen) }
        if mic { subjects.append(.mic) }
        if speech { subjects.append(.speech) }
        let asks = s.hasAny(["申请","请求授权","请求权限","打开权限","开通权限","帮我授权","去授权","开启权限","申请授权","请求一下"])
        let explanatory = s.hasAny(["怎么","为什么","如何","是否","需不需要","要不要","申请过","申请了","已经","可以吗","不需要","不用","是否能","能申请吗","我想知道","我可以","我来","需要申请吗"])
        if !subjects.isEmpty && (authorization || question || asks) {
            return asks && !explanatory ? .request(subjects) : .status(subjects)
        }
        if authorization || s.captures(#"(?:那|现在|好|好吧|请|帮我|你|就|先|去|再){0,9}(?:申请|申请一下|申请吧|再看一下权限|有了吗|好了没|现在呢)"#) != nil {
            let related = now < expires && !previous.isEmpty
            if related && asks && !explanatory && s.count <= 30 { return .request(previous) }
            if related && s.count <= 30 { return .status(previous) }
            if s.hasAny(["权限","授权"]) && s.count <= 36 { return .status(Right.desktop) }
        }
        return nil
    }

    public static func summary(for rights: [Right], allowed: Set<Right>, watching: Bool, hearing: Bool) -> String {
        let missing = rights.filter { !allowed.contains($0) }
        if !missing.isEmpty {
            let list = missing.map(\.title).joined(separator:"、")
            let head = rights.contains(.capture) && allowed.contains(.capture) ? "已允许看屏。" : ""
            return head + "还需在 macOS 允许「\(list)」。"
        }
        if rights == [.mic] { return hearing ? "麦克风已开启，正在接收声音。" : "麦克风已获允许。" }
        if rights == [.speech] { return "系统语音识别已获允许。" }
        if rights == [.capture] {
            return watching ? "已收到本机屏幕画面，可以直接问我屏幕上的内容。" : "录屏权限已允许。需要时可以查看当前屏幕。"
        }
        return rights.map(\.title).joined(separator:"、") + "均已允许，无需重复申请。"
    }
}
