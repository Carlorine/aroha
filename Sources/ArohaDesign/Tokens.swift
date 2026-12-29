import SwiftUI
import Observation
import ArohaCore

/// Corner radii (v1's `Radius`).
public enum Radius {
    public static let extraSmall: CGFloat = 6
    public static let small: CGFloat = 10
    public static let medium: CGFloat = 14
    public static let large: CGFloat = 20

    // By purpose. Rows and most fields use `Theme.cornerRadius`.
    /// Placeholders for a line of text.
    public static let line: CGFloat = 3
    /// Small labels.
    public static let tag: CGFloat = 4
    /// Small buttons and counts.
    public static let key: CGFloat = 5
    /// The marked choice inside a `track`.
    public static let choice: CGFloat = 6.5
    /// Buttons and fields.
    public static let button: CGFloat = 7
    /// A row of choices.
    public static let track: CGFloat = 8.5
    /// Icons of modules, blocks inside a panel.
    public static let tile: CGFloat = 9
    /// Cards.
    public static let card: CGFloat = 12
    /// A chat message.
    public static let bubble: CGFloat = 15
    /// Panels over the player, large sheets.
    public static let panel: CGFloat = 16
    /// The field for a chat message.
    public static let entry: CGFloat = 17
    /// The bar of a room.
    public static let bar: CGFloat = 25
    /// Round ends at any height.
    public static let pill: CGFloat = 999
}

/// Font sizes by purpose. Weight and design stay with the view.
public enum FontSize {
    /// Chevrons beside a small button.
    public static let micro: CGFloat = 8
    /// Marks inside a badge.
    public static let mini: CGFloat = 9
    /// Badges, small symbols.
    public static let badge: CGFloat = 10
    /// Labels in a capsule, shortcuts.
    public static let tag: CGFloat = 10.5
    /// Captions, small icons.
    public static let caption: CGFloat = 11
    /// Notes under a setting, secondary lines.
    public static let footnote: CGFloat = 11.5
    /// Explanations, secondary buttons.
    public static let body: CGFloat = 12
    /// Buttons, fields, menu rows.
    public static let control: CGFloat = 12.5
    /// Settings, lists.
    public static let text: CGFloat = 13
    /// Titles of rows, sidebar.
    public static let row: CGFloat = 13.5
    /// Headings inside a page.
    public static let heading: CGFloat = 14
    /// Headings of a panel, large icons.
    public static let subtitle: CGFloat = 15
    /// Titles of a message, module icons.
    public static let title: CGFloat = 16
    /// The playing song.
    public static let largeTitle: CGFloat = 18
    /// Symbol over a short message.
    public static let status: CGFloat = 26
    /// Symbol of the drop area.
    public static let drop: CGFloat = 28
    /// Symbol of a playback error.
    public static let alert: CGFloat = 30
    /// Title of a work.
    public static let hero: CGFloat = 34
    /// Symbol of an empty page, pairing code.
    public static let empty: CGFloat = 40
    /// Year in review: names and brand.
    public static let reviewLead: CGFloat = 17
    /// Year in review: the favourite work.
    public static let reviewWork: CGFloat = 23
    /// Year in review: places.
    public static let reviewRank: CGFloat = 25
    /// Year in review: page titles.
    public static let reviewTitle: CGFloat = 41
    /// Year in review: the year.
    public static let reviewYear: CGFloat = 100
}

/// Animations by purpose.
public enum Motion {
    /// A button going down.
    public static let press = Animation.easeOut(duration: 0.1)
    /// Rows and buttons under the pointer.
    public static let hover = Animation.easeOut(duration: 0.12)
    /// Cards under the pointer, changing pages.
    public static let cardHover = Animation.easeOut(duration: 0.14)
    /// Small things over the player.
    public static let tooltip = Animation.easeOut(duration: 0.15)
    /// Cards and buttons that come up over the player.
    public static let popUp = Animation.easeOut(duration: 0.18)
    /// Content that is there now.
    public static let appear = Animation.easeOut(duration: 0.2)
    /// Short messages of the player.
    public static let message = Animation.easeInOut(duration: 0.18)
    /// Notices that stay longer.
    public static let notice = Animation.easeInOut(duration: 0.2)
    /// The controls of the player.
    public static let chrome = Animation.easeInOut(duration: 0.25)
    /// Pages of the year in review.
    public static let page = Animation.easeInOut(duration: 0.35)
    /// The filling of the next-episode button.
    public static let countdown = Animation.linear(duration: 0.055)
    /// Going into a submenu.
    public static let submenu = Animation.snappy(duration: 0.18)
    /// Changing an order.
    public static let reorder = Animation.snappy(duration: 0.2)
    /// Unfolding a text.
    public static let expand = Animation.snappy(duration: 0.22)
    /// Bars at the foot of the window.
    public static let toast = Animation.snappy(duration: 0.25)
    /// The mark moving to another choice.
    public static let selection = Animation.spring(response: 0.24, dampingFraction: 0.85)
    /// Choosing a row in a list.
    public static let choice = Animation.spring(response: 0.26, dampingFraction: 0.84)
    /// Changing the season, opening the search.
    public static let focus = Animation.spring(response: 0.24, dampingFraction: 0.86)
    /// The sidebar column.
    public static let sidebar = Animation.spring(response: 0.30, dampingFraction: 0.86)
    /// The sidebar, from the menu.
    public static let sidebarToggle = Animation.spring(response: 0.26, dampingFraction: 0.86)
    /// Going to another page of the sidebar.
    public static let navigate = Animation.spring(response: 0.28, dampingFraction: 0.84)
    /// Hiding and restoring libraries.
    public static let edit = Animation.spring(response: 0.25, dampingFraction: 0.85)
    /// Folding a server.
    public static let collapse = Animation.spring(response: 0.25, dampingFraction: 0.86)
    /// Showing or hiding a library.
    public static let visibility = Animation.spring(response: 0.22, dampingFraction: 0.85)
}

/// Artwork shapes of cards.
public enum CardShape: Sendable, Hashable {
    case poster, square, wide
    /// width / height
    public var aspect: CGFloat {
        switch self {
        case .poster: 2.0 / 3.0
        case .square: 1
        case .wide: 16.0 / 9.0
        }
    }
}

/// Layout metrics of the Mac window (v1 `Dimens.of(.regular)` on macOS).
public struct Dimens: Sendable, Equatable {
    public var screenPadding: CGFloat = 24
    public var gutter: CGFloat = 16
    public var sectionSpacing: CGFloat = 22
    public var headingGap: CGFloat = 10
    public var focusRoom: CGFloat = 6
    public var posterWidth: CGFloat = 132

    public init(density: PosterDensity = .current) {
        switch density {
        case .compact: posterWidth = 112; gutter = 14
        case .regular: posterWidth = 132
        case .large: posterWidth = 164; gutter = 18
        }
    }

    public func cardWidth(_ shape: CardShape) -> CGFloat {
        switch shape {
        case .poster: posterWidth
        case .square: posterWidth * 1.2
        case .wide: posterWidth * 1.9
        }
    }

    /// Columns of a grid `width` wide: as many cards of at least ~posterWidth as fit.
    public func gridColumns(width: CGFloat, shape: CardShape) -> (count: Int, cell: CGFloat) {
        let minimum = cardWidth(shape)
        let count = max(Int((width + gutter) / (minimum + gutter)), 1)
        let cell = max((width - CGFloat(count - 1) * gutter) / CGFloat(count), 0)
        return (count, floor(cell))
    }
}

public enum PosterDensity: String, CaseIterable, Sendable {
    case compact, regular, large
    public var label: String {
        switch self {
        case .compact: "紧凑"
        case .regular: "标准"
        case .large: "大"
        }
    }
    public static var current: PosterDensity {
        PosterDensity(rawValue: Settings.string(.posterDensity, default: "regular")) ?? .regular
    }
}

public enum ArtworkQuality: String, CaseIterable, Identifiable, Sendable {
    case standard, high, original

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .standard: "标准"
        case .high: "高清"
        case .original: "原图"
        }
    }

    public static var current: ArtworkQuality {
        ArtworkQuality(rawValue: Settings.string(.artworkQuality, default: "high")) ?? .high
    }
}

/// Selectable app accent theme; defaults to timeless Monochrome (`极简黑白`).
public enum ThemeAccent: String, CaseIterable, Identifiable, Sendable {
    case monochrome, azure, amber

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .monochrome: "极简黑白"
        case .azure: "晴空蔚蓝"
        case .amber: "午夜暖金"
        }
    }

    public var swatchColor: Color {
        switch self {
        case .monochrome: Color(light: Color(rgb: 0x18181B), dark: Color(rgb: 0xF5F5F7))
        case .azure: Color(light: Color(rgb: 0x1D6FEB), dark: Color(rgb: 0x4B9BFF))
        case .amber: Color(light: Color(rgb: 0xB86B11), dark: Color(rgb: 0xF5B942))
        }
    }
}

/// Live observable theme accent state (locked to crisp Monochrome by default).
@MainActor @Observable
public final class ThemeState {
    public static let shared = ThemeState()

    public var accent: ThemeAccent {
        didSet {
            guard accent != oldValue else { return }
            Settings.set(.themeAccent, accent.rawValue)
        }
    }

    public init() {
        self.accent = .monochrome
        Settings.set(.themeAccent, ThemeAccent.monochrome.rawValue)
    }
}

public extension EnvironmentValues {
    @Entry var dimens: Dimens = Dimens(density: .regular)
}

public extension Theme {
    /// v1 secondary roles under their v1 names.
    static var onSurfaceVariant: Color { tertiaryText }
    static var scrim: Color { .black }
    static let live = Color(rgb: 0xE5251B)
    static let onLive = Color.white
    /// Shadows and thin edges on the pages, at a low opacity.
    static let shadow = Color.black
    static let warning = Color.orange
    static let caution = Color.yellow
    static let success = Color.green
}

public extension EnvironmentValues {
    /// Settings → 外观 → 显示已看标记.
    @Entry var showsWatchedBadges: Bool = true
}
