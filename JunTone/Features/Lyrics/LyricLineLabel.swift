import SwiftUI

/// Settings and the live panel use the same fonts, colors and multiline alignment.
struct LyricLineLabel: View {
    let text: String
    let style: LyricStyle
    let current: Bool
    @Environment(\.colorScheme) private var scheme

    private var color: Color {
        guard current else { return .secondary }
        switch style.highlight {
        case .accent: return .accentColor
        case .primary: return .primary
        case .orange: return scheme == .dark ? .orange : Color(red: 0.72, green: 0.29, blue: 0.02)
        case .teal: return scheme == .dark ? .mint : Color(red: 0, green: 0.42, blue: 0.39)
        }
    }

    private var font: Font {
        let size = CGFloat(style.size)
        let weight: Font.Weight = switch style.weight {
        case .regular: .regular
        case .medium: .medium
        case .bold: .bold
        }
        switch style.face {
        case .system: return .system(size: size, weight: weight)
        case .song, .kai:
            let family = style.face == .song ? "STSongti-SC" : "STKaitiSC"
            let variant = switch style.weight {
            case .regular: "Regular"
            case .medium: "Bold"
            case .bold: "Black"
            }
            return .custom("\(family)-\(variant)", fixedSize: size)
        }
    }

    var body: some View {
        let (alignment, edge): (TextAlignment, Alignment) = switch style.alignment {
        case .leading: (.leading, .leading)
        case .center: (.center, .center)
        case .trailing: (.trailing, .trailing)
        }
        Text(verbatim: text.isEmpty ? " " : text)
            .font(font).foregroundStyle(color)
            .lineSpacing(CGFloat(style.spacing) / 3)
            .multilineTextAlignment(alignment)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: edge)
            .contentShape(Rectangle())
    }
}
