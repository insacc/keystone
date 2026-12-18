import BrowserCore
import DesignSystem
import SwiftUI

/// The theme picker in the space sheet: a colour field with up to three
/// draggable dots, preset swatches, intensity, appearance, grain and a live
/// preview of the sidebar.
struct ThemeEditorView: View {
    @Binding var json: JSONText?
    let seedHex: String
    @State private var theme: SpaceTheme
    @Environment(\.colorScheme) private var colorScheme

    static let fieldSize = CGSize(width: 220, height: 120)

    init(json: Binding<JSONText?>, seedHex: String) {
        _json = json
        self.seedHex = seedHex
        _theme = State(initialValue: SpaceTheme.decode(json.wrappedValue) ?? SpaceTheme(seedHex: seedHex))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Theme").font(.subheadline.weight(.semibold))
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    field
                    dotButtons
                }
                ThemePreview(palette: palette)
            }
            presets
            HStack {
                Text("Intensity")
                Slider(value: $theme.intensity, in: 0...1)
            }
            Picker("Appearance", selection: $theme.appearance) {
                Text("Auto").tag(SpaceTheme.Appearance.auto)
                Text("Light").tag(SpaceTheme.Appearance.light)
                Text("Dark").tag(SpaceTheme.Appearance.dark)
            }
            .pickerStyle(.segmented)
            HStack {
                Toggle("Grain", isOn: Binding(get: { theme.grain > 0 }, set: { theme.grain = $0 ? 0.5 : 0 }))
                Slider(value: $theme.grain, in: 0...1).disabled(theme.grain == 0)
            }
        }
        .onChange(of: theme) { json = theme.json }
    }

    private var palette: ThemePalette {
        ThemeDerivation.palette(for: theme, systemIsDark: colorScheme == .dark)
    }

    // MARK: Colour field

    private var field: some View {
        let size = Self.fieldSize
        return ZStack(alignment: .topLeading) {
            Canvas { context, canvas in
                let columns = 48, rows = 16
                let cell = CGSize(width: canvas.width / CGFloat(columns), height: canvas.height / CGFloat(rows))
                for column in 0..<columns {
                    for row in 0..<rows {
                        let color = ColorField.color(x: (Double(column) + 0.5) / Double(columns),
                                                     y: (Double(row) + 0.5) / Double(rows))
                        let rect = CGRect(x: CGFloat(column) * cell.width, y: CGFloat(row) * cell.height,
                                          width: cell.width + 0.5, height: cell.height + 0.5)
                        context.fill(Path(rect), with: .color(Color(nsColor: color.nsColor)))
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle.continuous(CornerRadius.row))
            ForEach(Array(theme.dots.enumerated()), id: \.offset) { index, dot in
                Circle()
                    .fill(Color(nsColor: dot.color.nsColor))
                    .frame(width: 18, height: 18)
                    .overlay(Circle().stroke(.white, lineWidth: 2.5))
                    .shadow(color: .black.opacity(0.35), radius: 2)
                    .position(x: dot.x * size.width, y: dot.y * size.height)
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        theme.dots[index] = SpaceTheme.Dot(x: value.location.x / size.width,
                                                           y: value.location.y / size.height)
                    })
                    .accessibilityLabel("Colour \(index + 1)")
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private var dotButtons: some View {
        HStack(spacing: 6) {
            Button {
                let last = theme.dots.last ?? SpaceTheme.Dot(x: 0.5, y: 0.5)
                theme.dots.append(SpaceTheme.Dot(x: (last.x + 0.12).truncatingRemainder(dividingBy: 1), y: last.y))
            } label: { Image(systemName: "plus") }
                .disabled(theme.dots.count >= SpaceTheme.maxDots)
                .help("Add a colour (gradient)")
            Button { theme.dots.removeLast() } label: { Image(systemName: "minus") }
                .disabled(theme.dots.count <= 1)
                .help("Remove a colour")
            Spacer()
            Button("Reset") { theme = SpaceTheme(seedHex: seedHex) }
                .controlSize(.small)
        }
        .frame(width: Self.fieldSize.width)
    }

    private var presets: some View {
        HStack(spacing: 6) {
            ForEach(SpaceTheme.presets, id: \.name) { preset in
                Button { theme = preset.theme } label: {
                    Circle()
                        .fill(LinearGradient(colors: preset.theme.dots.map { Color(nsColor: $0.color.nsColor) },
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 20, height: 20)
                        .overlay(Circle().stroke(Color.primary.opacity(preset.theme == theme ? 0.9 : 0.15),
                                                 lineWidth: preset.theme == theme ? 2 : 1))
                }
                .buttonStyle(.plain)
                .help(preset.name)
                .accessibilityLabel(preset.name)
            }
        }
    }
}

/// A miniature sidebar drawn with the derived palette.
struct ThemePreview: View {
    let palette: ThemePalette

    var body: some View {
        let stops = palette.gradient.map { Color(nsColor: $0.nsColor) }
        VStack(alignment: .leading, spacing: 4) {
            row("Today", selected: true)
            row("Inbox", selected: false)
            row("Docs", selected: false)
            Spacer(minLength: 0)
            Circle().fill(Color(nsColor: palette.accent.nsColor)).frame(width: 8, height: 8)
        }
        .padding(8)
        .frame(width: 110, height: 120, alignment: .topLeading)
        .background(
            ZStack {
                Color(nsColor: palette.isDark ? ThemeDerivation.darkMaterial.nsColor : ThemeDerivation.lightMaterial.nsColor)
                LinearGradient(colors: stops.count == 1 ? stops + stops : stops, startPoint: .top, endPoint: .bottom)
                    .opacity(palette.sidebarOpacity)
            }
        )
        .clipShape(RoundedRectangle.continuous(CornerRadius.row))
        .overlay(RoundedRectangle.continuous(CornerRadius.row).stroke(Color.primary.opacity(0.1)))
        .accessibilityLabel("Theme preview")
    }

    private func row(_ title: String, selected: Bool) -> some View {
        Text(title)
            .font(.system(size: 11))
            .foregroundStyle(Color(nsColor: palette.text.nsColor))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle.continuous(CornerRadius.control)
                .fill(selected ? Color(nsColor: palette.selected.nsColor) : .clear))
    }
}
