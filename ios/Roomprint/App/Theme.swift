import SwiftUI
import UIKit

/// One look for the whole app: paper and ink, one accent, green for a size that is
/// confirmed and amber for one to check. Every colour has a light and a dark value, and all that
/// letters are written in stands out from what it is written on by 4.5 to 1 or more.
enum Theme {
    static let page = Color(light: 0xF6F5F1, dark: 0x0E1113)
    static let surface = Color(light: 0xFFFFFF, dark: 0x171B1E)
    static let surface2 = Color(light: 0xF0EEE8, dark: 0x1F2428)
    static let hairline = Color(light: 0xE4E1D8, dark: 0x2A3035)
    static let ink = Color(light: 0x14181B, dark: 0xECEEEF)
    static let ink2 = Color(light: 0x4E5860, dark: 0xA9B3BB)
    static let ink3 = Color(light: 0x646E77, dark: 0x8A959D)
    static let accent = Color(light: 0x0F766E, dark: 0x2DD4BF)
    static let onAccent = Color(light: 0xFFFFFF, dark: 0x04211E)
    static let accentSoft = Color(light: 0xE0F2EF, dark: 0x0F2F2C)
    static let good = Color(light: 0x127638, dark: 0x4ADE80)
    static let goodSoft = Color(light: 0xE4F4E9, dark: 0x10291A)
    static let warn = Color(light: 0xA84C08, dark: 0xFBBF24)
    static let warnSoft = Color(light: 0xFBF0DC, dark: 0x2E2208)
    static let bad = Color(light: 0xB42318, dark: 0xF97066)

    /// Behind pictures of furniture: light enough for a black chair, dark enough for a white one.
    static let stand = Color(light: 0xFFFFFF, dark: 0x4B555C)

    /// Every floating control. A breath of the page's own colour in it keeps the letters readable over a bright or a busy room.
    static let glass = Glass.regular.tint(Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x0E1113).withAlphaComponent(0.5) : UIColor(hex: 0xFFFFFF).withAlphaComponent(0.3) }))
    static let glassAccent = Glass.regular.tint(accent)
    /// Behind the name of a design: the same glass with some of the app's own colour in it, and dark enough for light letters over the camera.
    static let glassDesign = Glass.regular.tint(Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x0A3F3A).withAlphaComponent(0.72) : UIColor(hex: 0x0F766E).withAlphaComponent(0.22) }))

    static let corner: CGFloat = 22
    /// How things come and go, everywhere the same.
    static let move = Animation.spring(response: 0.42, dampingFraction: 0.86)
    static let quick = Animation.spring(response: 0.3, dampingFraction: 0.86)
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255, opacity: opacity)
    }
}
extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}

/// Metres, or feet and inches. One choice for the whole app, kept between launches.
enum Units: String, CaseIterable, Identifiable {
    case m, ft
    var id: String { rawValue }
    var name: String { self == .m ? "Metres" : "Feet and inches" }
    var short: String { self == .m ? "m" : "ft" }
    /// A floor's area. It comes from the scanner's outline, so it is an estimate and says so.
    func area(_ squareMetres: Double) -> String {
        "≈\u{00A0}" + (self == .m ? String(format: "%.1f m²", squareMetres) : "\(Int((squareMetres * 10.7639).rounded())) sq ft")
    }
}

enum Haptics {
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func pick() { UISelectionFeedbackGenerator().selectionChanged() }
    static func done() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func problem() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
}

// MARK: Pieces every screen is built from

/// A small heading above a group of things.
struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink2).accessibilityAddTraits(.isHeader)
    }
}

struct Card<Content: View>: View {
    var title: String?
    var padding: CGFloat
    var content: Content

    init(title: String? = nil, padding: CGFloat = 16, @ViewBuilder content: () -> Content) {
        self.title = title
        self.padding = padding
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title { SectionLabel(title) }
            content
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
    }
}

/// The one filled button on a screen.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .foregroundStyle(Theme.onAccent)
            .background(Theme.accent.opacity(enabled ? 1 : 0.35), in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}
/// A quieter button beside it.
struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .foregroundStyle(enabled ? Theme.ink : Theme.ink3)
            .background(Theme.surface2, in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}
/// A row that does something: it dims a little under the finger.
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.55 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// An action in a card: a picture, what it does, and a word more about it.
struct ActionRow: View {
    let icon: String
    let title: String
    var detail: String?
    var tint: Color = Theme.accent
    var trailing: String? = "chevron.right"

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body).foregroundStyle(tint == Theme.bad ? Theme.bad : Theme.ink)
                if let detail { Text(detail).font(.footnote).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            if let trailing { Image(systemName: trailing).font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink3) }
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A thin line between rows inside a card, starting where the words start.
struct RowLine: View {
    var body: some View { Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.leading, 46) }
}

// Glass that answers a finger gives up the finger, on iOS 27, when the button is made anew while the
// finger is on it: the button dims, and nothing happens. In a room that is just arriving, or is being
// worked out, things are made anew all the time. So the glass lies round the button and not in its
// label, and the button itself is left alone for as long as it looks the same.

/// What a button does. It can change without the button being touched.
private final class Deed: @unchecked Sendable {
    var now: () -> Void = {}
}

/// The picture on a round button that floats over the room, a photo or the camera.
struct FloatingIcon: View {
    let name: String
    var on = false
    var size: CGFloat = 44
    var body: some View {
        Image(systemName: name)
            .font(.system(size: size * 0.39, weight: .semibold))
            .foregroundStyle(on ? Theme.onAccent : Theme.ink)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: size, height: size)
            .touchable()
    }
}
extension View {
    /// A finger may land anywhere on a button of glass, beside its round corners as well, and a little outside it.
    func touchable() -> some View { contentShape(Rectangle().inset(by: -4)) }
}

/// A round button of glass.
struct FloatingButton: View {
    let name: String
    var on = false
    var size: CGFloat = 44
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var deed = Deed()

    var body: some View {
        deed.now = action
        return Face(name: name, on: on, size: size, isEnabled: isEnabled, deed: deed).equatable()
    }
    private struct Face: View, Equatable {
        let name: String, on: Bool, size: CGFloat, isEnabled: Bool, deed: Deed
        nonisolated static func == (a: Self, b: Self) -> Bool { a.name == b.name && a.on == b.on && a.size == b.size && a.isEnabled == b.isEnabled && a.deed === b.deed }
        var body: some View {
            Button { deed.now() } label: { FloatingIcon(name: name, on: on, size: size) }
                .buttonStyle(.plain)
                .glassEffect((on ? Theme.glassAccent : Theme.glass).interactive(isEnabled), in: .circle)
        }
    }
}

/// A word, or a picture and a word, on a capsule of glass; in the app's own colour when it is the thing to do.
struct GlassButton: View {
    let title: String
    var icon: String?
    var strong = false
    /// Something is going on that the button has begun.
    var busy = false
    var large = false
    var height: CGFloat = 44
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var deed = Deed()

    var body: some View {
        deed.now = action
        return Face(title: title, icon: icon, strong: strong, busy: busy, large: large, height: height, isEnabled: isEnabled, deed: deed).equatable()
    }
    private struct Face: View, Equatable {
        let title: String, icon: String?, strong: Bool, busy: Bool, large: Bool, height: CGFloat, isEnabled: Bool, deed: Deed
        nonisolated static func == (a: Self, b: Self) -> Bool {
            a.title == b.title && a.icon == b.icon && a.strong == b.strong && a.busy == b.busy && a.large == b.large && a.height == b.height && a.isEnabled == b.isEnabled && a.deed === b.deed
        }
        private var ink: Color { strong ? Theme.onAccent : Theme.ink }
        var body: some View {
            Button { deed.now() } label: {
                Group { if let icon { Label(title, systemImage: icon) } else { Text(title) } }
                    .font(large ? .headline : .subheadline.weight(.semibold))
                    .foregroundStyle(ink)
                    .opacity(busy ? 0 : 1)
                    .overlay { if busy { ProgressView().tint(ink) } }
                    .padding(.horizontal, large ? 29 : 17)
                    .frame(height: height)
                    .touchable()
            }
            .buttonStyle(.plain)
            .glassEffect((strong ? Theme.glassAccent : Theme.glass).interactive(isEnabled), in: .capsule)
        }
    }
}

/// A choice between a few pictures or words, on glass, with the chosen one filled.
struct GlassChoice<Value: Hashable>: View {
    struct Item { var value: Value; var title: String; var icon: String?; var label: String?; var id: String }
    let items: [Item]
    let chosen: Value
    var width: CGFloat = 78
    let choose: (Value) -> Void
    @Namespace private var space

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.value) { item in
                Button { if item.value != chosen { Haptics.pick(); choose(item.value) } } label: {
                    HStack(spacing: 6) {
                        if let icon = item.icon { Image(systemName: icon).font(.system(size: 14, weight: .semibold)) }
                        Text(item.title).font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(item.value == chosen ? Theme.onAccent : Theme.ink)
                    .frame(width: width, height: 38)
                    .background { if item.value == chosen { Capsule().fill(Theme.accent).matchedGeometryEffect(id: "chosen", in: space) } }
                    // The whole height of the glass answers.
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.label ?? item.title)
                .accessibilityAddTraits(item.value == chosen ? .isSelected : [])
                .accessibilityIdentifier(item.id)
            }
        }
        .padding(.horizontal, 4)
        .glassEffect(Theme.glass, in: .capsule)
        .animation(Theme.quick, value: chosen)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityElement(children: .contain)
    }
}

/// A short message that slides in from an edge and leaves by itself.
struct Toast: ViewModifier {
    @Binding var text: String?
    var edge: VerticalEdge = .bottom
    var far: CGFloat = 28
    func body(content: Content) -> some View {
        content.overlay(alignment: edge == .top ? .top : .bottom) {
            if let text {
                Text(text)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.page)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background(Theme.ink.opacity(0.94), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
                    .padding(.horizontal, 28)
                    .padding(edge == .top ? .top : .bottom, far)
                    .accessibilityIdentifier("toast")
                    .transition(.offset(y: edge == .top ? -24 : 24).combined(with: .opacity))
                    .task(id: text) {
                        try? await Task.sleep(for: .seconds(2.2))
                        withAnimation(.easeOut(duration: 0.25)) { self.text = nil }
                    }
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.82), value: text)
    }
}
extension View {
    func toast(_ text: Binding<String?>, at edge: VerticalEdge = .bottom, _ far: CGFloat = 28) -> some View { modifier(Toast(text: text, edge: edge, far: far)) }
}

/// How sure one size is, as a small mark beside the number.
struct SureBadge: View {
    let dim: Measurements.Dim
    let units: Units

    var body: some View {
        switch dim.sure {
        case "tape": mark("tape", icon: "ruler", fore: Theme.onAccent, back: Theme.accent)
        case "lidar", "agrees": mark(dim.plusMinus(units) ?? "LiDAR", icon: nil, fore: Theme.good, back: Theme.goodSoft)
        case "differs": mark("check", icon: "exclamationmark", fore: Theme.warn, back: Theme.warnSoft)
        case "design": mark("design", icon: nil, fore: Theme.accent, back: Theme.accentSoft)
        default: EmptyView()
        }
    }
    private func mark(_ text: String, icon: String?, fore: Color, back: Color) -> some View {
        HStack(spacing: 3) {
            if let icon { Image(systemName: icon).font(.system(size: 8.5, weight: .bold)) }
            Text(text).font(.caption2.weight(.semibold)).monospacedDigit()
        }
        .foregroundStyle(fore)
        .padding(.horizontal, 6).padding(.vertical, 2.5)
        .background(back, in: Capsule())
        .fixedSize()
    }
}
