import PencilKit
import SwiftUI
import UIKit

/// Monochrome chrome on warm paper with DM Sans. Color only carries meaning: status dots, unread, ink, errors.
/// Every surface color has a light and a dark value and follows the system (or the Settings override).
enum Theme {
    static let paperUI = dynamic(0xfbfbf9, 0x161615)
    static let paper = Color(uiColor: paperUI)
    static let surface = Color(uiColor: dynamic(0xffffff, 0x232321))
    static let dotUI = dynamic(0xd9d9d3, 0x3d3d39)
    static let ink = Color(uiColor: dynamic(0x22221f, 0xecece7))
    static let secondaryInk = Color(uiColor: dynamic(0x63645f, 0xa4a49d))
    static let accent = Color(uiColor: dynamic(0xfa6027, 0xff7a45))
    static let accentStrong = Color(uiColor: dynamic(0xdf4c13, 0xff8a5c))
    static let border = Color(uiColor: dynamic(0xe5e4df, 0x363632))
    static let live = Color(uiColor: dynamic(0x41a876, 0x4cc38a))
    static let hover = Color(uiColor: dynamic(0xf4f3f0, 0x2d2d2a))
    static let selected = Color(uiColor: dynamic(0xeae9e5, 0x3a3a36))
    static let shadow = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .black : UIColor(red: 0.16, green: 0.11, blue: 0.03, alpha: 1) })

    static func dynamic(_ light: UInt32, _ dark: UInt32) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? rgb(dark) : rgb(light) }
    }

    private static func rgb(_ v: UInt32) -> UIColor {
        UIColor(red: CGFloat(v >> 16 & 0xff) / 255, green: CGFloat(v >> 8 & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }

    /// An ink color as PencilKit shows it on screen: dark inks are inverted in dark mode (exports stay as picked).
    static func displayed(_ ink: UIColor) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? PKInkingTool.convertColor(ink, from: .light, to: .dark) : ink })
    }

    /// Dot spacing on the canvas, in canvas points.
    static let dotSpacing: CGFloat = 22

    static func font(_ size: CGFloat, bold: Bool = false, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(bold ? "DMSans-Bold" : "DMSans-Regular", size: size, relativeTo: style)
    }
}

/// Floating card used for every control group on the canvas.
struct FloatingCard: ViewModifier {
    var radius: CGFloat = 15
    func body(content: Content) -> some View {
        content
            .padding(3)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Theme.border, lineWidth: 1))
            .shadow(color: Theme.shadow.opacity(0.06), radius: 2, y: 2)
            .shadow(color: Theme.shadow.opacity(0.05), radius: 10, y: 6)
    }
}

extension View {
    func floatingCard(radius: CGFloat = 15) -> some View { modifier(FloatingCard(radius: radius)) }
}

/// 44 pt icon button. Monochrome: the active state is a soft gray fill, never a color.
struct IconButtonStyle: ButtonStyle {
    var size: CGFloat = 19
    var color: Color = Theme.ink
    var active = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size, weight: .regular))
            .foregroundStyle(active ? Theme.ink : color)
            .opacity(enabled ? 1 : 0.3)
            .frame(minWidth: 44, minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(active ? Theme.selected : configuration.isPressed ? Theme.hover : .clear))
            .contentShape(Rectangle())
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.font(16, bold: true))
            .foregroundStyle(Theme.paper)
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Theme.ink.opacity(configuration.isPressed ? 0.8 : 1)))
    }
}

/// The Arrakis mark (a sandworm-ish blob with two eyes), ported from the prototype's SVG (viewBox 42×40).
struct ArrakisMark: View {
    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width / 42, size.height / 40)
            ctx.scaleBy(x: s, y: s)
            var body = Path()
            body.move(to: CGPoint(x: 1, y: 32))
            body.addQuadCurve(to: CGPoint(x: 6, y: 20), control: CGPoint(x: 5, y: 29))
            body.addCurve(to: CGPoint(x: 37, y: 17), control1: CGPoint(x: 7, y: 1), control2: CGPoint(x: 34, y: -1))
            body.addQuadCurve(to: CGPoint(x: 42, y: 32), control: CGPoint(x: 38, y: 26))
            body.addQuadCurve(to: CGPoint(x: 27, y: 34), control: CGPoint(x: 34, y: 38))
            body.addQuadCurve(to: CGPoint(x: 13, y: 34), control: CGPoint(x: 20, y: 39))
            body.addQuadCurve(to: CGPoint(x: 1, y: 32), control: CGPoint(x: 6, y: 37))
            ctx.fill(body, with: .color(Theme.ink))
            ctx.stroke(Path(ellipseIn: CGRect(x: 9, y: 8, width: 24, height: 20)), with: .color(Theme.paper), lineWidth: 2.4)
            var eyes = Path()
            eyes.move(to: CGPoint(x: 17, y: 16)); eyes.addLine(to: CGPoint(x: 17, y: 20))
            eyes.move(to: CGPoint(x: 25, y: 16)); eyes.addLine(to: CGPoint(x: 25, y: 20))
            ctx.stroke(eyes, with: .color(Theme.paper), style: StrokeStyle(lineWidth: 3.1, lineCap: .round))
        }
        .aspectRatio(42 / 40, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
