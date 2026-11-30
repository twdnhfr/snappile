import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest

@testable import SnapPile
@testable import SnapPileCore

@MainActor
final class StackCardLayoutTests: XCTestCase {
    func testCardIsAlwaysASquareAndClampsToTheAvailableHeight() {
        XCTAssertEqual(StackLayout.cardSize(), CGSize(width: 175, height: 175))
        XCTAssertEqual(StackLayout.cardSize(maxHeight: 80), CGSize(width: 80, height: 80))
        XCTAssertEqual(StackLayout.cardSize(maxHeight: 0), CGSize(width: 1, height: 1))
    }

    func testPanelHeightDependsOnlyOnItemCount() {
        XCTAssertEqual(StackLayout.height(itemCount: 1, expanded: false), 66 + 175)
        XCTAssertEqual(StackLayout.height(itemCount: 3, expanded: false), 66 + 175 + 12)
        XCTAssertEqual(StackLayout.height(itemCount: 5, expanded: false), 66 + 175 + 12)
        XCTAssertEqual(StackLayout.height(itemCount: 2, expanded: true), 66 + 175 * 2 + 8 + 2)
        XCTAssertEqual(StackLayout.height(itemCount: 10, expanded: true), 540)
    }

    func testExpiryScheduleStopsAfterInitialEntryWhenPinned() {
        let start = Date(timeIntervalSince1970: 1_000)
        let pinnedEntries = Array(ExpirySchedule(expiration: nil).entries(from: start, mode: .normal))
        XCTAssertEqual(pinnedEntries, [start])

        let expiring = ExpirySchedule(expiration: start.addingTimeInterval(75))
        let ticks = Array(expiring.entries(from: start, mode: .normal).prefix(4))
        XCTAssertEqual(
            ticks,
            [
                start,
                start.addingTimeInterval(15),
                start.addingTimeInterval(16),
                start.addingTimeInterval(17),
            ])
    }

    func testRenderSyntheticCardsForVisualInspection() throws {
        _ = NSApplication.shared
        let model = AppController()
        defer { model.store.removeAll(includingPinned: true) }
        let outputDirectory = try TestOutput.directory()

        for (name, dimensions) in [("panorama", (1920, 1080)), ("square", (1000, 1000)), ("portrait", (900, 1900))] {
            let (width, height) = dimensions
            let image = try syntheticImage(width: width, height: height)
            let item = ScreenshotItem(
                pngData: Data(), thumbnail: image,
                pixelWidth: width, pixelHeight: height, createdAt: Date())
            let size = StackLayout.cardSize()
            let hostingView = NSHostingView(
                rootView: ScreenshotCard(model: model, item: item)
                    .environment(\.colorScheme, .light))
            hostingView.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(
                contentRect: hostingView.frame, styleMask: .borderless,
                backing: .buffered, defer: false)
            window.contentView = hostingView
            hostingView.layoutSubtreeIfNeeded()
            hostingView.displayIfNeeded()
            let bitmap = try XCTUnwrap(hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds))
            hostingView.cacheDisplay(in: hostingView.bounds, to: bitmap)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: outputDirectory.appendingPathComponent("stack-card-\(name).png"))
            let scale = CGFloat(bitmap.pixelsWide) / size.width
            XCTAssertEqual(scale, CGFloat(bitmap.pixelsHigh) / size.height, accuracy: 0.01)
            XCTAssertEqual(scale, window.backingScaleFactor, accuracy: 0.1)
            let edgeColor = try XCTUnwrap(bitmap.colorAt(x: 4, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB))
            XCTAssertGreaterThan(
                saturation(edgeColor), 0.2,
                "Color preview is missing at the edge in \(name)")
        }
    }

    func testNativeStackFrontCardFitsViewportsAndBackCardTakesOver() throws {
        _ = NSApplication.shared
        let model = AppController()
        defer { model.store.removeAll(includingPinned: true) }
        let outputDirectory = try TestOutput.directory()
        let cases: [(String, Int, Int, CGFloat?)] = [
            ("small", 295, 236, nil), ("portrait", 180, 380, nil),
            ("square", 240, 240, nil), ("panorama", 480, 135, nil),
            ("476", 180, 380, 476),
        ]
        for (name, width, height, heightLimit) in cases {
            model.store.removeAll(includingPinned: true)
            let backID = try model.store.add(
                pngData: syntheticPNG(width: 64, height: 64), pixelWidth: 64, pixelHeight: 64,
                createdAt: Date(timeIntervalSince1970: 1))
            let frontID = try model.store.add(
                pngData: syntheticPNG(width: width, height: height), pixelWidth: width, pixelHeight: height,
                createdAt: Date(timeIntervalSince1970: 2))
            let hostSize = CGSize(
                width: StackLayout.width,
                height: heightLimit ?? StackLayout.height(itemCount: model.store.items.count, expanded: false))
            let host = NSHostingView(rootView: StackView(model: model).environment(\.colorScheme, .light))
            host.sizingOptions = []
            host.frame = NSRect(origin: .zero, size: hostSize)
            let window = NSWindow(
                contentRect: NSRect(origin: CGPoint(x: -3000, y: -3000), size: hostSize),
                styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.orderOut(nil) }
            window.orderFront(nil)
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()

            let thumbnails = findThumbnailViews(in: host)
            XCTAssertEqual(thumbnails.count, 1, "The collapsed stack shows one front thumbnail view")
            let thumbnail = try XCTUnwrap(thumbnails.first)
            XCTAssertEqual(thumbnail.bounds.size, CGSize(width: 175, height: 175))
            let imageFrame = thumbnail.convert(thumbnail.bounds, to: host)
            XCTAssertTrue(
                host.bounds.insetBy(dx: -1, dy: -1).contains(imageFrame), "Image exceeds the panel bounds in \(name)")
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
            let y = Int((host.isFlipped ? imageFrame.midY : host.bounds.height - imageFrame.midY) * scale)
            let left = try XCTUnwrap(
                bitmap.colorAt(x: Int((imageFrame.minX + 3) * scale), y: y)?.usingColorSpace(.deviceRGB))
            let right = try XCTUnwrap(
                bitmap.colorAt(x: Int((imageFrame.maxX - 3) * scale), y: y)?.usingColorSpace(.deviceRGB))
            XCTAssertGreaterThan(saturation(left), 0.2, "Empty left edge in \(name)")
            XCTAssertGreaterThan(saturation(right), 0.2, "Empty right edge in \(name)")
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: outputDirectory.appendingPathComponent("stack-adaptive-\(name).png"))

            model.store.remove(id: frontID)
            host.setFrameSize(
                CGSize(
                    width: StackLayout.width,
                    height: StackLayout.height(itemCount: model.store.items.count, expanded: false)))
            // The card label names its screenshot, so it identifies which item is shown.
            let backLabel = L10n.format("Screenshot %@", try XCTUnwrap(model.store.item(id: backID)).suggestedFilename)
            let deadline = Date(timeIntervalSinceNow: 2)
            var labels: [String] = []
            repeat {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
                host.layoutSubtreeIfNeeded()
                labels = findThumbnailViews(in: host).compactMap { $0.accessibilityLabel() }
            } while labels != [backLabel] && Date() < deadline
            XCTAssertEqual(labels, [backLabel], "After deleting the front card, the back card takes over in \(name)")
        }
    }

    private func findThumbnailViews(in view: NSView) -> [DraggableThumbnail.ThumbnailView] {
        var result: [DraggableThumbnail.ThumbnailView] = []
        if let thumbnail = view as? DraggableThumbnail.ThumbnailView { result.append(thumbnail) }
        for child in view.subviews { result.append(contentsOf: findThumbnailViews(in: child)) }
        return result
    }

    private func saturation(_ color: NSColor) -> CGFloat {
        max(color.redComponent, color.greenComponent, color.blueComponent)
            - min(color.redComponent, color.greenComponent, color.blueComponent)
    }

    private func syntheticImage(width: Int, height: Int) throws -> NSImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.systemTeal.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(NSColor.systemOrange.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: max(1, width / 5), height: height))
        return NSImage(cgImage: try XCTUnwrap(context.makeImage()), size: NSSize(width: width, height: height))
    }

    private func syntheticPNG(width: Int, height: Int) throws -> Data {
        let image = try syntheticImage(width: width, height: height)
        let data = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        let rep = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        CGImageDestinationAddImage(destination, rep, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
