import DesignSystem
import SwiftUI

struct ChangelogView: View {
    static let size = CGSize(width: 530, height: 570)
    @Environment(\.colorScheme) private var scheme
    private let solidViolet = Color(red: 0.38, green: 0.25, blue: 0.81)
    private var violet: Color {
        scheme == .dark ? Color(red: 0.73, green: 0.64, blue: 1) : solidViolet
    }

    let version: String
    let support: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 21) {
                    change("sparkles", "A changelog you can revisit",
                           "See what changed after each update. Choose Help › What’s New in Keystone to come back anytime.")
                    change("heart", "Support Keystone",
                           "You can now leave a one-time tip from the Help menu or search for “coffee” in the command bar.")
                    Divider()
                    previous("0.0.6", "Settings and tab management",
                             "Drag downloads into other apps. We redesigned Settings and fixed a crash when dragging tabs.")
                    previous("0.0.5", "Video and external links",
                             "Skip 10 seconds in Picture in Picture. Keystone asks before opening links in another app.")
                }
                .padding(.horizontal, 30)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack(spacing: 12) {
                footerButton(action: support, background: violet.opacity(0.05)) {
                    Label("Buy Me a Coffee", systemImage: "cup.and.saucer.fill")
                        .foregroundStyle(violet)
                }
                .help("Choose a one-time amount on Stripe in a new tab")
                Spacer()
                footerButton(action: dismiss, background: solidViolet) {
                    Text("Done").foregroundStyle(.white)
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .onExitCommand(perform: dismiss)
    }

    private func footerButton<Content: View>(action: @escaping () -> Void, background: Color,
                                             @ViewBuilder label: () -> Content) -> some View {
        let height: CGFloat = 28
        let radius = CornerRadius.capsule(height: height)
        return Button(action: action) {
            label()
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 14)
                .frame(height: height)
        }
        .buttonStyle(ChromeButtonStyle(cornerRadius: radius))
        .background(background, in: RoundedRectangle.continuous(radius))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(version.isEmpty ? "Keystone" : "Keystone " + version)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
            Text("What’s New")
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
        .padding(.leading, 30)
        .padding(.bottom, 23)
        .frame(maxWidth: .infinity, minHeight: 134, alignment: .bottomLeading)
        .background(alignment: .bottomTrailing) {
            KeystoneArch().frame(width: 236, height: 118).offset(x: 17, y: 16)
        }
        .clipped()
        .background(LinearGradient(colors: [
            Color(red: 0.15, green: 0.10, blue: 0.36),
            Color(red: 0.34, green: 0.22, blue: 0.72),
            Color(red: 0.57, green: 0.43, blue: 0.94),
        ], startPoint: .bottomLeading, endPoint: .topTrailing))
    }

    private func change(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(violet)
                .frame(width: 36, height: 36)
                .background(violet.opacity(0.1), in: RoundedRectangle.continuous(CornerRadius.row))
                .accessibilityHidden(true)
            copy(title, detail)
        }
    }

    private func previous(_ number: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(number).font(.callout.monospacedDigit().weight(.medium)).foregroundStyle(.primary.opacity(0.74))
                .frame(width: 36)
            copy(title, detail)
        }
    }

    private func copy(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Text(detail).font(.body).foregroundStyle(.primary.opacity(0.74)).lineSpacing(2)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The segmented arch and bright central stone from the browser icon.
private struct KeystoneArch: View {
    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height)
            for index in 0..<9 {
                let start = Angle.degrees(Double(180 + index * 20) + 1)
                let end = start + .degrees(18)
                let radius = size.height * (index == 4 ? 1 : 0.94)
                var stone = Path()
                stone.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: false)
                stone.addArc(center: center, radius: size.height * 0.56, startAngle: end, endAngle: start, clockwise: true)
                stone.closeSubpath()
                let opacity = index == 4 ? 0.95 : 0.48 - Double(abs(index - 4)) * 0.08
                context.fill(stone, with: .color(.white.opacity(opacity)))
            }
        }
        .accessibilityHidden(true)
    }
}
