import Foundation

public enum NotificationParser {
    /// Apple CoreData / Cocoa reference date: 2001-01-01 00:00:00 UTC
    private static let cocoaEpochOffset: TimeInterval = 978_307_200

    public static func parseRecord(
        recId: Int64,
        appIdentifier: String,
        plistData: Data,
        deliveredDateCocoa: Double?,
        style: Int?
    ) -> RawNotificationRecord? {
        guard let plist = try? PropertyListSerialization.propertyList(
            from: plistData,
            options: [],
            format: nil
        ) as? [String: Any] else {
            return nil
        }

        let req = plist["req"] as? [String: Any] ?? [:]
        let requestIdentifier = (req["iden"] as? String)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let title = (req["titl"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle = (req["subt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let body = (req["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let deepLink = req["durl"] as? String

        let resolvedBundleId = (plist["app"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? appIdentifier
        let rawDate = deliveredDateCocoa ?? (plist["date"] as? Double)
        let deliveredAt: Date
        if let rawDate, rawDate > 0 {
            deliveredAt = Date(timeIntervalSince1970: rawDate + cocoaEpochOffset)
        } else {
            deliveredAt = Date()
        }

        let resolvedStyle = style ?? (plist["styl"] as? Int)

        guard !title.isEmpty || !body.isEmpty else {
            return nil
        }

        return RawNotificationRecord(
            recId: recId,
            bundleId: resolvedBundleId,
            requestIdentifier: requestIdentifier,
            title: title,
            subtitle: subtitle,
            body: body,
            deepLinkURL: deepLink,
            deliveredAt: deliveredAt,
            style: resolvedStyle
        )
    }
}
