import AppKit
import SnapPileCore
import SwiftUI

let pileAccent = Color(red: 0.14, green: 0.64, blue: 0.53)

enum StackLayout {
    static let contentWidth: CGFloat = 175
    static let width: CGFloat = contentWidth + 36
    static let maxCardHeight: CGFloat = 175
    static let layerOffset: CGFloat = 6
    static let cardSpacing: CGFloat = 8
    /// Header row plus the paddings around the card area.
    static let chromeHeight: CGFloat = 66
    static let maxExpandedHeight: CGFloat = 540
    static func depth(itemCount: Int) -> CGFloat { CGFloat(min(max(itemCount - 1, 0), 2)) * layerOffset }

    /// Cards are always square, so browsing between formats keeps the panel height stable.
    static func cardSize(maxHeight: CGFloat = maxCardHeight) -> CGSize {
        let side = max(1, min(contentWidth, maxHeight))
        return CGSize(width: side, height: side)
    }

    static func height(itemCount: Int, expanded: Bool) -> CGFloat {
        let cardHeight = cardSize().height
        guard expanded else { return chromeHeight + cardHeight + depth(itemCount: itemCount) }
        let cardsHeight = CGFloat(itemCount) * cardHeight
        let spacing = CGFloat(max(itemCount - 1, 0)) * cardSpacing
        return min(maxExpandedHeight, chromeHeight + max(cardsHeight + spacing + 2, 182))
    }
}

struct StackView: View {
    @ObservedObject var model: AppController
    @ObservedObject var store: ScreenshotStore
    @ObservedObject var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    init(model: AppController) {
        self.model = model
        store = model.store
        settings = model.settings
    }

    var body: some View {
        GeometryReader { proxy in
            stackContent(maxCardHeight: availableMaxCardHeight(proxy.size.height))
        }
    }

    private func availableMaxCardHeight(_ viewportHeight: CGFloat) -> CGFloat {
        let reserved =
            StackLayout.chromeHeight + (model.isExpanded ? 0 : StackLayout.depth(itemCount: store.items.count))
        return max(80, min(StackLayout.maxCardHeight, viewportHeight - reserved))
    }

    @ViewBuilder
    private func stackContent(maxCardHeight: CGFloat) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                Text(L10n.text("SnapPile")).font(.system(size: 11, weight: .semibold))
                Button(action: model.toggleExpanded) {
                    Text(
                        verbatim: model.isExpanded || store.items.count < 2
                            ? "\(store.items.count)" : L10n.format("%ld / %ld", model.stackPosition, store.items.count)
                    )
                    .font(.system(size: 9, weight: .semibold, design: .rounded)).monospacedDigit()
                    .padding(.horizontal, 4).padding(.vertical, 3)
                    .background(.primary.opacity(0.07), in: Capsule())
                }.buttonStyle(.plain).help(
                    L10n.format(
                        "Image %ld of %ld · Scroll to browse · Click for all images", model.stackPosition,
                        store.items.count)
                )
                .accessibilityLabel(
                    model.isExpanded
                        ? L10n.format("%ld images", store.items.count)
                        : L10n.format("Image %ld of %ld", model.stackPosition, store.items.count))
                Spacer(minLength: 2)
                SmallIconButton(L10n.text("New Capture"), symbol: "plus", action: model.beginCapture)
                SmallIconButton(L10n.text("Hide Pile"), symbol: "minus", action: model.hideStack)
            }.frame(height: 24).padding(.horizontal, 2)
            if model.isExpanded {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(store.items) { item in
                            ScreenshotCard(model: model, item: item, maxCardHeight: maxCardHeight)
                        }
                    }.padding(.bottom, 2)
                }.scrollIndicators(.hidden)
            } else if let item = model.selectedStackItem {
                let cardSize = StackLayout.cardSize(maxHeight: maxCardHeight)
                ZStack(alignment: .top) {
                    ForEach(Array(store.items.prefix(3).enumerated().reversed()), id: \.element.id) { index, _ in
                        if index > 0 {
                            RoundedRectangle(cornerRadius: 10)
                                .fill(.background)
                                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.12)))
                                .frame(width: cardSize.width, height: cardSize.height)
                                .offset(y: CGFloat(index) * StackLayout.layerOffset)
                                .accessibilityHidden(true)
                        }
                    }
                    ScreenshotCard(model: model, item: item, maxCardHeight: maxCardHeight)
                        .id(item.id)
                        .transition(
                            .asymmetric(
                                insertion: .offset(x: settings.side == .right ? 24 : -24).combined(with: .opacity),
                                removal: .opacity))
                }.frame(
                    width: StackLayout.contentWidth,
                    height: cardSize.height + StackLayout.depth(itemCount: store.items.count), alignment: .top)
            }
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.09)))
        .overlay(alignment: .bottom) {
            if let message = model.message {
                Label(
                    message, systemImage: model.messageIsError ? "exclamationmark.circle.fill" : "checkmark.circle.fill"
                )
                .font(.system(size: 10, weight: .medium)).lineLimit(3)
                .foregroundStyle(model.messageIsError ? Color.orange : Color.primary)
                .padding(.horizontal, 9).padding(.vertical, 7)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .padding(12).allowsHitTesting(false)
            }
        }
        .shadow(color: .black.opacity(0.16), radius: 8, x: 0, y: 3)
        .padding(10)
        .animation(
            reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85), value: model.selectedStackItem?.id)
    }
}

struct ScreenshotCard: View {
    @ObservedObject var model: AppController
    let item: ScreenshotItem
    var maxCardHeight: CGFloat = StackLayout.maxCardHeight
    @State private var hovering = false
    @State private var shakes: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let cardSize = StackLayout.cardSize(maxHeight: maxCardHeight)
        let minutes = model.settings.expiryMinutes
        DraggableThumbnail(
            item: item, onClick: { model.preview(item.id) }, onDragError: { model.notify($0, error: true) },
            contentMode: .fill
        )
        .frame(width: cardSize.width, height: cardSize.height)
        .background(.primary.opacity(0.045))
        .help(
            L10n.format(
                "%ld × %ld · %@ · Click for Preview", item.pixelWidth, item.pixelHeight,
                lifetimeText(item, minutes: model.settings.expiryMinutes))
        )
        .overlay(alignment: .topTrailing) {
            overlayActions(compact: cardSize.width < 110).padding(3)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.08)))
                .opacity(hovering ? 1 : 0.85).padding(6)
        }
        .overlay(alignment: .bottomLeading) {
            TimelineView(ExpirySchedule(expiration: item.isPinned ? nil : item.expirationDate(minutes: minutes))) {
                context in
                let soon = isExpiringSoon(item, minutes: minutes, now: context.date)
                let secondsLeft = Int(ceil(expiryRemaining(item, minutes: minutes, now: context.date) ?? 0))
                if hovering || soon {
                    Text(
                        L10n.format(
                            "%ld × %ld · %@", item.pixelWidth, item.pixelHeight,
                            lifetimeText(item, minutes: minutes, now: context.date))
                    )
                    .font(.system(size: 9, weight: soon ? .semibold : .regular)).monospacedDigit()
                    .foregroundStyle(soon ? Color.red : Color.primary)
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .background(.regularMaterial, in: Capsule())
                    .onChange(of: secondsLeft, initial: true) { _, seconds in
                        // A short shake every ten seconds of the final minute, and once on entering it.
                        guard soon, seconds > 0, !reduceMotion, seconds % 10 == 0 else { return }
                        withAnimation(.easeInOut(duration: 0.5)) { shakes += 3 }
                    }
                }
            }.padding(6).allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.10)))
        .modifier(ShakeEffect(animatableData: shakes))
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
        .contextMenu {
            Button(L10n.text("Copy")) { model.copy(item.id) }
            Button(L10n.text("Save…")) { model.save(item.id) }
            Button(item.isPinned ? L10n.text("Unpin") : L10n.text("Pin")) { model.store.togglePin(id: item.id) }
            Divider()
            Button(L10n.text("Delete"), role: .destructive) { model.delete(item.id) }
        }
    }

    @ViewBuilder
    private func overlayActions(compact: Bool) -> some View {
        if compact {
            VStack(spacing: 1) {
                actionButtons
            }
        } else {
            HStack(spacing: 1) {
                actionButtons
            }
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        OverlayIconButton(L10n.text("Copy"), symbol: "doc.on.doc") { model.copy(item.id) }
        OverlayIconButton(L10n.text("Save"), symbol: "square.and.arrow.down") { model.save(item.id) }
        OverlayIconButton(
            item.isPinned ? L10n.text("Unpin") : L10n.text("Pin"), symbol: item.isPinned ? "pin.fill" : "pin",
            selected: item.isPinned
        ) { model.store.togglePin(id: item.id) }
        OverlayIconButton(L10n.text("Delete"), symbol: "trash") { model.delete(item.id) }
    }
}

private struct OverlayIconButton: View {
    let title: String
    let symbol: String
    var selected = false
    let action: () -> Void
    init(_ title: String, symbol: String, selected: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.selected = selected
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .medium))
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(selected ? pileAccent : Color.primary)
            .help(title).accessibilityLabel(title)
    }
}

struct SmallIconButton: View {
    let title: String
    let symbol: String
    var tint: Color = .secondary
    let action: () -> Void
    init(_ title: String, symbol: String, tint: Color = .secondary, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.tint = tint
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .medium)).frame(width: 23, height: 23)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(tint).help(title).accessibilityLabel(title)
    }
}
/// Below this many seconds the remaining time counts down in seconds and turns red.
let expiryWarningInterval: TimeInterval = 60

/// Seconds until an unpinned item expires; nil for pinned items or when expiry is off.
func expiryRemaining(_ item: ScreenshotItem, minutes: Int, now: Date = Date()) -> TimeInterval? {
    guard !item.isPinned, let expiration = item.expirationDate(minutes: minutes) else { return nil }
    return max(0, expiration.timeIntervalSince(now))
}

func isExpiringSoon(_ item: ScreenshotItem, minutes: Int, now: Date = Date()) -> Bool {
    guard let remaining = expiryRemaining(item, minutes: minutes, now: now) else { return false }
    return remaining <= expiryWarningInterval
}

func lifetimeText(_ item: ScreenshotItem, minutes: Int, now: Date = Date()) -> String {
    if item.isPinned { return L10n.text("Pinned") }
    let remaining = expiryRemaining(item, minutes: minutes, now: now) ?? 0
    if remaining <= 0 { return L10n.text("Expiring") }
    if remaining <= expiryWarningInterval { return L10n.format("%ld s left", Int(ceil(remaining))) }
    return L10n.format("%ld min. left", Int(ceil(remaining / 60)))
}

/// Ticks every 30 s while minutes are shown, every second during the final minute,
/// and stops after the initial render when there is no expiration (pinned items).
struct ExpirySchedule: TimelineSchedule {
    let expiration: Date?

    func entries(from start: Date, mode: Mode) -> Entries { Entries(upcoming: start, expiration: expiration) }

    struct Entries: Sequence, IteratorProtocol {
        var upcoming: Date?
        let expiration: Date?

        mutating func next() -> Date? {
            guard let current = upcoming else { return nil }
            guard let warningStart = expiration?.addingTimeInterval(-expiryWarningInterval) else {
                upcoming = nil
                return current
            }
            if current < warningStart {
                upcoming = Swift.min(current.addingTimeInterval(30), warningStart)
            } else {
                upcoming = current.addingTimeInterval(1)
            }
            return current
        }
    }
}

/// Remaining lifetime that updates live and turns red during the final minute.
struct LifetimeLabel: View {
    let item: ScreenshotItem
    let minutes: Int
    var font: Font = .system(size: 11)
    var color: Color = .secondary

    var body: some View {
        TimelineView(ExpirySchedule(expiration: item.isPinned ? nil : item.expirationDate(minutes: minutes))) {
            context in
            Text(lifetimeText(item, minutes: minutes, now: context.date)).font(font).monospacedDigit()
                .foregroundStyle(isExpiringSoon(item, minutes: minutes, now: context.date) ? Color.red : color)
        }
    }
}

/// Horizontal shake; each whole step of `animatableData` is one back-and-forth swing.
struct ShakeEffect: GeometryEffect {
    var animatableData: CGFloat
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: sin(animatableData * .pi * 2) * 4, y: 0))
    }
}
