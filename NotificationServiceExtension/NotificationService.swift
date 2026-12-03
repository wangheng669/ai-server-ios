import ImageIO
import UniformTypeIdentifiers
import UserNotifications

final class NotificationService: UNNotificationServiceExtension {
    private struct Delivery {
        let id: UUID
        let original: UNNotificationContent
        let handler: (UNNotificationContent) -> Void
        var imageTask: URLSessionDownloadTask?
    }

    private let deliveryLock = NSLock()
    private var pendingDelivery: Delivery?

    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        let original = request.content
        let id = UUID()
        let previous = deliveryLock.withLock {
            let previous = pendingDelivery
            pendingDelivery = Delivery(id: id, original: original, handler: contentHandler)
            return previous
        }
        if let previous {
            previous.imageTask?.cancel()
            previous.handler(previous.original)
        }

        // Person posts display the Focus icon in the expanded notification.
        guard original.categoryIdentifier != "person-post",
              let value = original.userInfo["image_url"] as? String,
              let url = URL(string: value),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            finish(id: id, with: original)
            return
        }

        var urlRequest = URLRequest(url: url, timeoutInterval: 12)
        urlRequest.cachePolicy = .returnCacheDataElseLoad
        let imageTask = URLSession.shared.downloadTask(with: urlRequest) { [weak self] location, response, error in
            guard let self else { return }
            guard error == nil, let location, let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let source = CGImageSourceCreateWithURL(location as CFURL, nil),
                  let identifier = CGImageSourceGetType(source),
                  let type = UTType(identifier as String), type.conforms(to: .image),
                  let fileExtension = type.preferredFilenameExtension,
                  let content = original.mutableCopy() as? UNMutableNotificationContent else {
                finish(id: id, with: original)
                return
            }
            let fileURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(id.uuidString)
                .appendingPathExtension(fileExtension)
            do {
                try FileManager.default.moveItem(at: location, to: fileURL)
                let attachment = try UNNotificationAttachment(
                    identifier: "notification-image",
                    url: fileURL,
                    options: nil
                )
                content.attachments = [attachment]
                guard let delivery = takeDelivery(id: id) else {
                    try? FileManager.default.removeItem(at: fileURL)
                    return
                }
                delivery.handler(content)
            } catch {
                try? FileManager.default.removeItem(at: fileURL)
                finish(id: id, with: original)
            }
        }
        let canStart = deliveryLock.withLock {
            guard pendingDelivery?.id == id else { return false }
            pendingDelivery?.imageTask = imageTask
            return true
        }
        if canStart {
            imageTask.resume()
        } else {
            imageTask.cancel()
        }
    }

    override func serviceExtensionTimeWillExpire() {
        guard let delivery = takeDelivery() else { return }
        delivery.imageTask?.cancel()
        delivery.handler(delivery.original)
    }

    private func finish(id: UUID, with content: UNNotificationContent) {
        takeDelivery(id: id)?.handler(content)
    }

    private func takeDelivery(id: UUID? = nil) -> Delivery? {
        deliveryLock.withLock {
            guard let delivery = pendingDelivery, id == nil || delivery.id == id else { return nil }
            pendingDelivery = nil
            return delivery
        }
    }
}
