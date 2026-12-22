import SwiftUI
import UIKit

/// Monochrome chrome on warm paper with DM Sans. Color only carries meaning: status dots, unread, ink, errors.
enum Theme {
    static let paper = Color(red: 0xfb / 255, green: 0xfb / 255, blue: 0xf9 / 255)
    static let paperUI = UIColor(red: 0xfb / 255, green: 0xfb / 255, blue: 0xf9 / 255, alpha: 1)
    static let dotUI = UIColor(red: 0xd9 / 255, green: 0xd9 / 255, blue: 0xd3 / 255, alpha: 1)
    static let ink = Color(red: 0x22 / 255, green: 0x22 / 255, blue: 0x1f / 255)
    static let secondaryInk = Color(red: 0x63 / 255, green: 0x64 / 255, blue: 0x5f / 255)
    static let accent = Color(red: 0xfa / 255, green: 0x60 / 255, blue: 0x27 / 255)
    static let accentSoft = Color(red: 0xff / 255, green: 0xe8 / 255, blue: 0xda / 255)
    static let accentStrong = Color(red: 0xdf / 255, green: 0x4c / 255, blue: 0x13 / 255)
    static let border = Color(red: 0xe5 / 255, green: 0xe4 / 255, blue: 0xdf / 255)
    static let live = Color(red: 0x41 / 255, green: 0xa8 / 255, blue: 0x76 / 255)
    static let hover = Color(red: 0xf4 / 255, green: 0xf3 / 255, blue: 0xf0 / 255)
    static let selected = Color(red: 0xea / 255, green: 0xe9 / 255, blue: 0xe5 / 255)

    /// Dot spacing on the canvas, in canvas points.
    static let dotSpacing: CGFloat = 22

    static func font(_ size: CGFloat, bold: Bool = false, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(bold ? "DMSans-Bold" : "DMSans-Regular", size: size, relativeTo: style)
    }
}

/// Floating white card used for every control group on the canvas.
struct FloatingCard: ViewModifier {
    var radius: CGFloat = 15
    func body(content: Content) -> some View {
        content
            .padding(3)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.white))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Theme.border, lineWidth: 1))
            .shadow(color: Color(red: 0.16, green: 0.11, blue: 0.03).opacity(0.06), radius: 2, y: 2)
            .shadow(color: Color(red: 0.16, green: 0.11, blue: 0.03).opacity(0.03), radius: 10, y: 6)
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
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(configuration.isPressed ? Color.black : Theme.ink))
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
            ctx.fill(body, with: .color(Color(red: 0x20 / 255, green: 0x20 / 255, blue: 0x1e / 255)))
            ctx.stroke(Path(ellipseIn: CGRect(x: 9, y: 8, width: 24, height: 20)), with: .color(.white), lineWidth: 2.4)
            var eyes = Path()
            eyes.move(to: CGPoint(x: 17, y: 16)); eyes.addLine(to: CGPoint(x: 17, y: 20))
            eyes.move(to: CGPoint(x: 25, y: 16)); eyes.addLine(to: CGPoint(x: 25, y: 20))
            ctx.stroke(eyes, with: .color(.white), style: StrokeStyle(lineWidth: 3.1, lineCap: .round))
        }
        .aspectRatio(42 / 40, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
