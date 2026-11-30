import AppKit
import Combine
import ImageIO
import UniformTypeIdentifiers

public struct ScreenshotItem: Identifiable {
    public let id: UUID
    public let pngData: Data
    public let thumbnail: NSImage
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let createdAt: Date
    public let suggestedFilename: String
    public internal(set) var isPinned: Bool

    public init(
        id: UUID = UUID(), pngData: Data, thumbnail: NSImage, pixelWidth: Int,
        pixelHeight: Int, createdAt: Date, isPinned: Bool = false
    ) {
        self.id = id
        self.pngData = pngData
        self.thumbnail = thumbnail
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.createdAt = createdAt
        self.suggestedFilename = Self.makeSuggestedFilename(for: createdAt)
        self.isPinned = isPinned
    }

    private static func makeSuggestedFilename(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "Screenshot_%04d-%02d-%02d_%02d-%02d-%02d.png",
            parts.year ?? 0, parts.month ?? 0, parts.day ?? 0,
            parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
    }

    public func expirationDate(minutes: Int) -> Date? {
        guard minutes > 0 else { return nil }
        return createdAt.addingTimeInterval(TimeInterval(minutes) * 60)
    }
}

public enum ScreenshotStoreError: LocalizedError, Equatable {
    case invalidPNG
    case invalidDimensions
    case imageTooLarge
    case capacityExceeded

    public var errorDescription: String? {
        switch self {
        case .invalidPNG: return L10n.text("The file is not a valid PNG image.")
        case .invalidDimensions:
            return L10n.text("The specified image dimensions are invalid or do not match the PNG.")
        case .imageTooLarge: return L10n.text("The PNG exceeds the memory limit.")
        case .capacityExceeded:
            return L10n.text("The image cannot be captured because pinned screenshots use the available capacity.")
        }
    }
}

@MainActor
public final class ScreenshotStore: ObservableObject {
    @Published public private(set) var items: [ScreenshotItem] = []

    public var maxItems: Int { didSet { enforceLimits() } }
    public var expiryMinutes: Int
    public let byteLimit: Int
    private let now: () -> Date

    public init(
        maxItems: Int = 20, expiryMinutes: Int = 30,
        byteLimit: Int = 256 * 1024 * 1024, now: @escaping () -> Date = Date.init
    ) {
        self.maxItems = max(1, maxItems)
        self.expiryMinutes = expiryMinutes
        self.byteLimit = max(0, byteLimit)
        self.now = now
    }

    public var totalBytes: Int { items.reduce(0) { $0 + $1.pngData.count } }

    @discardableResult
    public func add(
        pngData: Data, pixelWidth: Int, pixelHeight: Int,
        createdAt: Date? = nil
    ) throws -> UUID {
        guard pngData.count <= byteLimit else { throw ScreenshotStoreError.imageTooLarge }
        guard pixelWidth > 0, pixelHeight > 0 else { throw ScreenshotStoreError.invalidDimensions }
        guard let source = CGImageSourceCreateWithData(pngData as CFData, nil),
            CGImageSourceGetCount(source) > 0,
            CGImageSourceGetType(source) == UTType.png.identifier as CFString,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        else {
            throw ScreenshotStoreError.invalidPNG
        }
        guard width == pixelWidth, height == pixelHeight else { throw ScreenshotStoreError.invalidDimensions }
        guard
            let thumbnailCG = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 520,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                ] as CFDictionary)
        else {
            throw ScreenshotStoreError.invalidPNG
        }

        let id = UUID()
        let date = createdAt ?? now()
        let size = NSSize(width: thumbnailCG.width, height: thumbnailCG.height)
        let candidate = ScreenshotItem(
            id: id, pngData: pngData,
            thumbnail: NSImage(cgImage: thumbnailCG, size: size),
            pixelWidth: pixelWidth, pixelHeight: pixelHeight,
            createdAt: date)

        // Calculate admission on a copy first. This keeps the operation atomic on failure.
        var accepted = items
        accepted.insert(candidate, at: 0)
        while accepted.count > max(1, maxItems) || accepted.reduce(0, { $0 + $1.pngData.count }) > byteLimit {
            guard
                let index = accepted.enumerated()
                    .filter({ !$0.element.isPinned && $0.element.id != id })
                    .min(by: { $0.element.createdAt < $1.element.createdAt })?.offset
            else {
                throw ScreenshotStoreError.capacityExceeded
            }
            accepted.remove(at: index)
        }
        guard accepted.contains(where: { $0.id == id }) else { throw ScreenshotStoreError.capacityExceeded }
        items = accepted.sorted { $0.createdAt > $1.createdAt }
        return id
    }

    public func enforceLimits() {
        while items.count > max(1, maxItems) || totalBytes > byteLimit {
            guard let oldest = items.filter({ !$0.isPinned }).min(by: { $0.createdAt < $1.createdAt }) else { break }
            removeItems { $0.id == oldest.id }
        }
    }

    public func remove(id: UUID) { removeItems { $0.id == id } }

    public func removeAll(includingPinned: Bool = false) {
        removeItems { includingPinned || !$0.isPinned }
    }

    public func togglePin(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        // No limit check here: pinning cannot exceed a limit, and an unpinned image
        // stays until the next capture needs its space or it expires.
        items[index].isPinned.toggle()
    }

    public func removeExpired() {
        let current = now()
        removeItems { item in
            guard !item.isPinned, let expiration = item.expirationDate(minutes: expiryMinutes) else { return false }
            return expiration <= current
        }
    }

    /// Assigns only on an actual removal: every write to `items` publishes and
    /// refreshes the UI, and expiry runs every few seconds.
    private func removeItems(where shouldRemove: (ScreenshotItem) -> Bool) {
        let kept = items.filter { !shouldRemove($0) }
        if kept.count != items.count { items = kept }
    }

    public func item(id: UUID) -> ScreenshotItem? { items.first { $0.id == id } }
}
