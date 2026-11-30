#if os(iOS)
import CoreGraphics
import Foundation
import UniformTypeIdentifiers
@preconcurrency import UserNotifications

enum PushctlAttachmentDownloader {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 15
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }()

    static func download(_ attachment: PushctlNotificationAttachment) async -> UNNotificationAttachment? {
        guard let scheme = attachment.url.scheme?.lowercased(),
              ["https", "http"].contains(scheme), attachment.url.host != nil,
              attachment.url.user == nil, attachment.url.password == nil else { return nil }

        var destination: URL?
        do {
            let (file, response) = try await session.download(from: attachment.url)
            defer { try? FileManager.default.removeItem(at: file) }
            try Task.checkCancellation()
            guard let response = response as? HTTPURLResponse, (200...299).contains(response.statusCode) else { return nil }
            let mimeType = response.mimeType.flatMap { UTType(mimeType: $0) }
            let hintedType = attachment.typeHint.flatMap { $0.contains("/") ? UTType(mimeType: $0) : UTType($0) }
            let originalExtension = response.url?.pathExtension ?? attachment.url.pathExtension
            let originalType = UTType(filenameExtension: originalExtension)
            let type = hintedType ?? (mimeType == .data ? nil : mimeType) ?? originalType
            let maximum = maximumSize(for: type)
            guard let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  bytes > 0, bytes <= maximum else { return nil }

            let path = FileManager.default.temporaryDirectory
                .appendingPathComponent("pushctl-\(UUID().uuidString)")
                .appendingPathExtension(type?.preferredFilenameExtension ?? "media")
            destination = path
            try FileManager.default.moveItem(at: file, to: path)
            let result = try UNNotificationAttachment(
                identifier: attachment.id ?? UUID().uuidString,
                url: path,
                options: options(for: attachment, type: type)
            )
            return result
        } catch {
            if let destination { try? FileManager.default.removeItem(at: destination) }
            return nil
        }
    }

    private static func maximumSize(for type: UTType?) -> Int {
        if type?.conforms(to: .audio) == true { return 5 * 1_000_000 }
        if type?.conforms(to: .image) == true { return 10 * 1_000_000 }
        return 50 * 1_000_000
    }

    private static func options(for attachment: PushctlNotificationAttachment, type: UTType?) -> [String: Any] {
        var options: [String: Any] = [:]
        if let type { options[UNNotificationAttachmentOptionsTypeHintKey] = type.identifier }
        if let hidden = attachment.thumbnailHidden { options[UNNotificationAttachmentOptionsThumbnailHiddenKey] = hidden }
        if let time = attachment.thumbnailTime { options[UNNotificationAttachmentOptionsThumbnailTimeKey] = time }
        if let rect = attachment.thumbnailClippingRect {
            options[UNNotificationAttachmentOptionsThumbnailClippingRectKey] = CGRect(
                x: rect.x, y: rect.y, width: rect.width, height: rect.height
            ).dictionaryRepresentation
        }
        return options
    }
}
#endif
