import Foundation

public enum PetKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case mochi
    case poko
    case pip

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .mochi: return "Mochi"
        case .poko: return "Poko"
        case .pip: return "Pip"
        }
    }

    public var subtitle: String {
        switch self {
        case .mochi: return "奶油团雀猫 · 软糯手办感"
        case .poko: return "发条邮差柴 · 递信仪式感"
        case .pip: return "玻璃眸小夜灵 · 暗夜微光"
        }
    }
}

public enum PerchAnchor: String, CaseIterable, Codable, Identifiable, Sendable {
    case notch
    case desk
    case right
    case left

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .notch: return "刘海"
        case .desk: return "桌面"
        case .right: return "右边"
        case .left: return "左边"
        }
    }
}

public enum AlertLevel: String, CaseIterable, Codable, Sendable {
    case urgent
    case calendar
    case normal
    case quiet

    public var label: String {
        switch self {
        case .urgent: return "大事醒目（红旗）"
        case .calendar: return "日程提醒（铜铃）"
        case .normal: return "柔和吐泡"
        case .quiet: return "仅静默收纳"
        }
    }
}

public enum AppDeliveryMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case priority
    case normal
    case quiet

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .priority: return "大事醒目"
        case .normal: return "柔和吐泡"
        case .quiet: return "仅静默收"
        }
    }
}

public enum NativeBannerHealth: String, Codable, Sendable {
    case silent          // style=0, writes to db2 silently (ideal!)
    case doublePopBanner // style=1/2, native banner also pops
    case disabled        // notifications completely off in System Settings
    case unknown
}

public struct AppRule: Identifiable, Codable, Equatable, Sendable {
    public var id: String // lowercase bundle identifier
    public var bundleId: String // original-case bundle identifier
    public var displayName: String
    public var takenOver: Bool
    public var mode: AppDeliveryMode
    public var nativeHealth: NativeBannerHealth
    public var colorHex: String

    public init(
        bundleId: String,
        displayName: String,
        takenOver: Bool = true,
        mode: AppDeliveryMode = .normal,
        nativeHealth: NativeBannerHealth = .unknown,
        colorHex: String = "#2b63c9"
    ) {
        self.id = bundleId.lowercased()
        self.bundleId = bundleId
        self.displayName = displayName
        self.takenOver = takenOver
        self.mode = mode
        self.nativeHealth = nativeHealth
        self.colorHex = colorHex
    }
}

public struct KeywordRule: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var keywords: String
    public var action: AlertLevel
    public var enabled: Bool

    public init(id: String = UUID().uuidString, keywords: String, action: AlertLevel, enabled: Bool = true) {
        self.id = id
        self.keywords = keywords
        self.action = action
        self.enabled = enabled
    }

    public var parsedTerms: [String] {
        keywords
            .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "、" || $0.isWhitespace })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

public struct RawNotificationRecord: Equatable, Sendable {
    public let recId: Int64
    public let bundleId: String
    public let requestIdentifier: String?
    public let title: String
    public let subtitle: String
    public let body: String
    public let deepLinkURL: String?
    public let deliveredAt: Date
    public let style: Int?

    public init(
        recId: Int64,
        bundleId: String,
        requestIdentifier: String? = nil,
        title: String,
        subtitle: String = "",
        body: String,
        deepLinkURL: String? = nil,
        deliveredAt: Date = Date(),
        style: Int? = nil
    ) {
        self.recId = recId
        self.bundleId = bundleId
        self.requestIdentifier = requestIdentifier
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.deepLinkURL = deepLinkURL
        self.deliveredAt = deliveredAt
        self.style = style
    }
}

public struct NotificationItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let recId: Int64
    public let bundleId: String
    public let appName: String
    public let colorHex: String
    public let title: String
    public let body: String
    public let deepLinkURL: String?
    public let deliveredAt: Date
    public let level: AlertLevel
    public let triageTag: String
    public let isWeChatMaskedPreview: Bool

    public init(
        id: String = UUID().uuidString,
        recId: Int64,
        bundleId: String,
        appName: String,
        colorHex: String,
        title: String,
        body: String,
        deepLinkURL: String?,
        deliveredAt: Date,
        level: AlertLevel,
        triageTag: String,
        isWeChatMaskedPreview: Bool = false
    ) {
        self.id = id
        self.recId = recId
        self.bundleId = bundleId
        self.appName = appName
        self.colorHex = colorHex
        self.title = title
        self.body = body
        self.deepLinkURL = deepLinkURL
        self.deliveredAt = deliveredAt
        self.level = level
        self.triageTag = triageTag
        self.isWeChatMaskedPreview = isWeChatMaskedPreview
    }
}

public struct PersistedConfig: Codable, Equatable, Sendable {
    public var pet: PetKind
    public var anchor: PerchAnchor
    public var deskX: Double?
    public var deskY: Double?
    public var autoFoldSeconds: Int
    public var magneticSnap: Bool
    public var hideInFullScreen: Bool
    public var suppressWhenAppIsFrontmost: Bool
    public var takeOverUnknownAppsByDefault: Bool
    public var autoSilenceMasterEnabled: Bool
    public var silencedByPetNotiIds: [String]
    public var originalFlagsByBundleId: [String: Int64]
    public var appRules: [AppRule]
    public var keywordRules: [KeywordRule]

    public static func defaultConfig() -> PersistedConfig {
        PersistedConfig(
            pet: .mochi,
            anchor: .notch,
            deskX: nil,
            deskY: nil,
            autoFoldSeconds: 5,
            magneticSnap: true,
            hideInFullScreen: true,
            suppressWhenAppIsFrontmost: true,
            takeOverUnknownAppsByDefault: true,
            autoSilenceMasterEnabled: true,
            silencedByPetNotiIds: [],
            originalFlagsByBundleId: [:],
            appRules: [
                AppRule(bundleId: "com.electron.lark", displayName: "飞书", takenOver: true, mode: .priority, colorHex: "#2b63c9"),
                AppRule(bundleId: "com.tencent.xinWeChat", displayName: "微信", takenOver: true, mode: .normal, colorHex: "#22a055"),
                AppRule(bundleId: "com.apple.iCal", displayName: "日历", takenOver: true, mode: .priority, colorHex: "#d94e34"),
                AppRule(bundleId: "net.nutstore.osxapp", displayName: "坚果云", takenOver: true, mode: .quiet, colorHex: "#c97d1d"),
                AppRule(bundleId: "com.tencent.weread", displayName: "微信读书", takenOver: false, mode: .normal, colorHex: "#2488d8"),
                AppRule(bundleId: "com.apple.MobileSMS", displayName: "信息", takenOver: true, mode: .normal, colorHex: "#28b463"),
                AppRule(bundleId: "com.apple.mail", displayName: "邮件", takenOver: true, mode: .normal, colorHex: "#3a7bd5")
            ],
            keywordRules: [
                KeywordRule(id: "r-urgent", keywords: "@了你, @你, 紧急, 报警, 评审", action: .urgent, enabled: true),
                KeywordRule(id: "r-cal", keywords: "分钟后, 验证码, 会议, 日程", action: .calendar, enabled: true),
                KeywordRule(id: "r-quiet", keywords: "同步完成, 已备份, 已同步", action: .quiet, enabled: true)
            ]
        )
    }

    enum CodingKeys: String, CodingKey {
        case pet, anchor, deskX, deskY, autoFoldSeconds, magneticSnap, hideInFullScreen
        case suppressWhenAppIsFrontmost
        case takeOverUnknownAppsByDefault, autoSilenceMasterEnabled, silencedByPetNotiIds
        case originalFlagsByBundleId, appRules, keywordRules
    }

    public init(
        pet: PetKind,
        anchor: PerchAnchor,
        deskX: Double?,
        deskY: Double?,
        autoFoldSeconds: Int,
        magneticSnap: Bool,
        hideInFullScreen: Bool,
        suppressWhenAppIsFrontmost: Bool = true,
        takeOverUnknownAppsByDefault: Bool,
        autoSilenceMasterEnabled: Bool = true,
        silencedByPetNotiIds: [String] = [],
        originalFlagsByBundleId: [String: Int64] = [:],
        appRules: [AppRule],
        keywordRules: [KeywordRule]
    ) {
        self.pet = pet
        self.anchor = anchor
        self.deskX = deskX
        self.deskY = deskY
        self.autoFoldSeconds = autoFoldSeconds
        self.magneticSnap = magneticSnap
        self.hideInFullScreen = hideInFullScreen
        self.suppressWhenAppIsFrontmost = suppressWhenAppIsFrontmost
        self.takeOverUnknownAppsByDefault = takeOverUnknownAppsByDefault
        self.autoSilenceMasterEnabled = autoSilenceMasterEnabled
        self.silencedByPetNotiIds = silencedByPetNotiIds
        self.originalFlagsByBundleId = originalFlagsByBundleId
        self.appRules = appRules
        self.keywordRules = keywordRules
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let def = Self.defaultConfig()
        pet = try c.decodeIfPresent(PetKind.self, forKey: .pet) ?? def.pet
        anchor = try c.decodeIfPresent(PerchAnchor.self, forKey: .anchor) ?? def.anchor
        deskX = try c.decodeIfPresent(Double.self, forKey: .deskX)
        deskY = try c.decodeIfPresent(Double.self, forKey: .deskY)
        autoFoldSeconds = try c.decodeIfPresent(Int.self, forKey: .autoFoldSeconds) ?? def.autoFoldSeconds
        magneticSnap = try c.decodeIfPresent(Bool.self, forKey: .magneticSnap) ?? def.magneticSnap
        hideInFullScreen = try c.decodeIfPresent(Bool.self, forKey: .hideInFullScreen) ?? def.hideInFullScreen
        suppressWhenAppIsFrontmost = try c.decodeIfPresent(Bool.self, forKey: .suppressWhenAppIsFrontmost) ?? def.suppressWhenAppIsFrontmost
        takeOverUnknownAppsByDefault = try c.decodeIfPresent(Bool.self, forKey: .takeOverUnknownAppsByDefault) ?? def.takeOverUnknownAppsByDefault
        autoSilenceMasterEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoSilenceMasterEnabled) ?? def.autoSilenceMasterEnabled
        silencedByPetNotiIds = try c.decodeIfPresent([String].self, forKey: .silencedByPetNotiIds) ?? []
        originalFlagsByBundleId = try c.decodeIfPresent([String: Int64].self, forKey: .originalFlagsByBundleId) ?? [:]
        appRules = try c.decodeIfPresent([AppRule].self, forKey: .appRules) ?? def.appRules
        keywordRules = try c.decodeIfPresent([KeywordRule].self, forKey: .keywordRules) ?? def.keywordRules
    }
}
