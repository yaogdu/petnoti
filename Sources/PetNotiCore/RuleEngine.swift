import Foundation

public enum RuleDecision: Equatable, Sendable {
    case ignored
    case quiet(NotificationItem)
    case deliver(NotificationItem)
}

public enum NotificationRuleEngine {
    public static func evaluate(
        record: RawNotificationRecord,
        appRules: [AppRule],
        keywordRules: [KeywordRule],
        takeOverUnknownApps: Bool
    ) -> RuleDecision {
        let lowerId = record.bundleId.lowercased()
        let matchedApp = appRules.first { $0.id == lowerId }

        if let matchedApp, !matchedApp.takenOver {
            return .ignored
        }
        if matchedApp == nil && !takeOverUnknownApps {
            return .ignored
        }

        // Ignore noisy macOS internal system center daemons unless explicitly added in appRules
        if matchedApp == nil && lowerId.hasPrefix("_system_center_:") {
            return .ignored
        }

        let appName = matchedApp?.displayName ?? prettyName(from: record.bundleId)
        let colorHex = matchedApp?.colorHex ?? colorForBundleId(lowerId)
        let appMode = matchedApp?.mode ?? .normal

        let isWeChat = lowerId.contains("xinwechat")
        let isWeChatMasked = isWeChat && record.title.isEmpty

        let displayTitle: String
        if !record.title.isEmpty {
            displayTitle = record.subtitle.isEmpty ? record.title : "\(record.title) · \(record.subtitle)"
        } else {
            displayTitle = appName
        }

        let displayBody = record.body.isEmpty ? displayTitle : record.body
        let haystack = "\(record.title) \(record.subtitle) \(record.body)"

        // 1. Keyword rule match takes highest precedence
        var level: AlertLevel?
        var triageTag: String = ""

        for rule in keywordRules where rule.enabled {
            if let hit = rule.parsedTerms.first(where: { haystack.localizedCaseInsensitiveContains($0) }) {
                level = rule.action
                triageTag = "命中规则 · \(hit)"
                break
            }
        }

        // 2. Fall back to app-level delivery mode (respects explicit quiet/normal/priority for Calendar too!)
        if level == nil {
            switch appMode {
            case .priority:
                if lowerId == "com.apple.ical" {
                    level = .calendar
                    triageTag = "日程提醒"
                } else {
                    level = .urgent
                    triageTag = "高优应用"
                }
            case .normal:
                level = .normal
                triageTag = isWeChatMasked ? "微信隐私占位" : "刚刚"
            case .quiet:
                level = .quiet
                triageTag = "已静默收纳"
            }
        }

        let resolvedLevel = level ?? .normal
        let item = NotificationItem(
            recId: record.recId,
            bundleId: matchedApp?.bundleId ?? record.bundleId,
            appName: appName,
            colorHex: colorHex,
            title: displayTitle,
            body: displayBody,
            deepLinkURL: record.deepLinkURL,
            deliveredAt: record.deliveredAt,
            level: resolvedLevel,
            triageTag: triageTag,
            isWeChatMaskedPreview: isWeChatMasked
        )

        if resolvedLevel == .quiet {
            return .quiet(item)
        }
        return .deliver(item)
    }

    /// Returns a 24-hour persistent deduplication key ONLY for Apple Calendar/Reminders event re-posts
    /// (which macOS re-inserts with a fresh rec_id on every iCloud sync / usernoted restart).
    /// Includes normalized content so edited events still notify, and returns nil for all other apps so
    /// W3C Notification tags, chat thread IDs, and static-ID timers are never black-holed.
    public static func persistentDedupeKey(for record: RawNotificationRecord) -> String? {
        guard let reqId = record.requestIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !reqId.isEmpty else {
            return nil
        }
        let lowerBundle = record.bundleId.lowercased()
        let isPersistentEventSource = lowerBundle == "com.apple.ical"
            || lowerBundle == "com.apple.reminders"
            || reqId.hasPrefix("com.apple.calendar.notifications.")
        guard isPersistentEventSource else {
            return nil
        }
        return "\(lowerBundle)::\(reqId)::\(record.title)::\(record.subtitle)::\(record.body)"
    }

    public static func prettyName(from bundleId: String) -> String {
        let cleaned = bundleId
            .replacingOccurrences(of: "_system_center_:", with: "")
            .split(separator: ".")
            .last
            .map(String.init) ?? bundleId
        return cleaned.isEmpty ? bundleId : cleaned
    }

    private static func colorForBundleId(_ lowerId: String) -> String {
        let palette = ["#2b63c9", "#22a055", "#d94e34", "#7c4dff", "#c97d1d", "#2488d8"]
        var hash = 0
        for scalar in lowerId.unicodeScalars {
            hash = (hash &* 31 &+ Int(scalar.value)) & 0x7fffffff
        }
        return palette[hash % palette.count]
    }
}
