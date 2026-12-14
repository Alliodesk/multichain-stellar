import DyorLite
import SwiftUI
import UIKit

// The brand's surfaces for the system's grouped containers: a List or Form sits on Paper (Midnight in dark) with its rows
// on brand cards, instead of the system's grey grouped background and white rows. Swap and onboarding draw their own.

/// A `List` in the brand's surfaces: rows on `brandCard`, the ground `brandCanvas`. A row that sets its own
/// `listRowBackground` (a clear one under an inline error, a chip strip) keeps it: the row's own setting is the nearer one.
struct BrandList<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        List { content.listRowBackground(Color.brandCard) }
            .brandListGround()
            .labeledContentStyle(BrandLabeledContentStyle())
    }
}

/// A `Form` in the brand's surfaces, as `BrandList`.
struct BrandForm<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Form { content.listRowBackground(Color.brandCard) }
            .brandListGround()
            .labeledContentStyle(BrandLabeledContentStyle())
    }
}

/// `LabeledContent` in the brand's inks, laid out as the system lays it out: the label in ink, the value in the brand's
/// secondary ink. The system's value colour is its own secondary label grey (or the ink at reduced opacity under a
/// foreground style), which reads under 4.5:1 on a brand card. A label or value that sets its own colour keeps it.
struct BrandLabeledContentStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        LabeledContent {
            configuration.content.foregroundStyle(Color.brandInkSecondary)
        } label: {
            configuration.label.foregroundStyle(Color.brandInk)
        }
        // The system's layout for the inner one: this style again would draw itself forever.
        .labeledContentStyle(.automatic)
    }
}

extension View {
    /// The ground behind a List or Form: the system's grouped background hidden, `brandCanvas` behind it (under the safe
    /// areas too). The navigation bar is on the same ground once rows scroll under it, from `BrandAppearance`: never
    /// `toolbarBackground`, which makes SwiftUI give the bar appearances of its own with the title in the system font.
    func brandListGround() -> some View {
        scrollContentBackground(.hidden)
            .background(Color.brandCanvas.ignoresSafeArea())
    }

    /// A section header's or footer's text: the serif at the footnote size, in the brand's secondary ink (the system's
    /// grey reads under 4.5:1 on Paper). The grouped list style sets its own font on headers and footers, nearer than the
    /// app's root font, so each one sets the serif here; text inside that sets its own font or colour keeps it.
    func brandSectionNote() -> some View {
        font(.brand(.footnote)).foregroundStyle(Color.brandInkSecondary)
    }

    /// A `ContentUnavailableView`'s title in the brand's type and ink: the view's own is the system's title2 bold in SF.
    func brandUnavailableTitle() -> some View {
        font(.brandHeadline).foregroundStyle(Color.brandInk)
    }

    /// A `ContentUnavailableView`'s description in the serif callout and the brand's secondary ink (the system's grey
    /// reads under 4.5:1 on Paper and on a card).
    func brandUnavailableNote() -> some View {
        font(.brandCallout).foregroundStyle(Color.brandInkSecondary)
    }
}

/// A destructive button's label in the brand's Negative (5.6:1 on a light card, 6.8:1 on a dark one), where the role's
/// own system red reads under 4.5:1 on brand cards; in the secondary ink while the button is disabled. The role stays on
/// the button, for VoiceOver and the system's dialogs.
private struct BrandDestructiveLabel: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content.foregroundStyle(isEnabled ? Color.negative : Color.brandInkSecondary)
    }
}

extension View {
    /// The label of a `Button(role: .destructive)` in the brand's Negative (`BrandDestructiveLabel`).
    func brandDestructive() -> some View { modifier(BrandDestructiveLabel()) }
}

/// `ContentUnavailableView.search` in the brand's type and inks, for a search that found nothing.
struct BrandSearchUnavailable: View {
    let query: String

    var body: some View {
        ContentUnavailableView {
            Label {
                Text("No Results for “\(query)”", comment: "A search that found nothing, as a heading. The value is what was typed").brandUnavailableTitle()
            } icon: {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.brandInkSecondary)
            }
        } description: {
            Text("Check the spelling or try a new search.", comment: "Under No Results for “…”: what to do next").brandUnavailableNote()
        }
    }
}

/// The brand's colours and serif for the UIKit controls SwiftUI draws through: `Picker` in the segmented style (the track
/// on `brandControl`, the chosen segment on `brandCanvas`, the words in ink), navigation bar titles (Bold, in ink), bar
/// buttons and tab bar labels. Set once, at launch, before any is made. A navigation bar is on `brandCanvas` once content
/// scrolls under it and has no background at the scroll edge; the tab bar keeps the system's.
///
/// A screen's `toolbarBackground` (or `toolbarColorScheme`) makes SwiftUI give its navigation item appearances of its
/// own, built from the system's defaults, and the inline and large titles then draw in the system font: the brand's bar
/// background is set here instead, for every bar.
@MainActor
enum BrandAppearance {
    static func apply() {
        let segmented = UISegmentedControl.appearance()
        segmented.backgroundColor = .brandToken(.control)
        segmented.selectedSegmentTintColor = .brandToken(.canvas)
        segmented.setTitleTextAttributes([.foregroundColor: UIColor.brandToken(.inkSecondary),
                                          .font: BrandFont.uiFont(size: segmentSize)], for: .normal)
        segmented.setTitleTextAttributes([.foregroundColor: UIColor.brandToken(.ink),
                                          .font: BrandFont.uiFont(size: segmentSize, bold: true)], for: .selected)

        let bar = UINavigationBar.appearance()
        bar.standardAppearance = navigationBar(transparent: false)
        bar.scrollEdgeAppearance = navigationBar(transparent: true)
        bar.compactAppearance = navigationBar(transparent: false)
        bar.compactScrollEdgeAppearance = navigationBar(transparent: true)

        let item = UIBarButtonItem.appearance()
        for state in [UIControl.State.normal, .highlighted, .disabled] {
            item.setTitleTextAttributes([.font: barButtonFont], for: state)
        }

        // The tab bar's labels: TabView's bar reads its titles from UITabBarAppearance, not from UITabBarItem's proxy.
        let tabs = UITabBar.appearance()
        tabs.standardAppearance = tabBar()
        tabs.scrollEdgeAppearance = tabBar()
    }

    /// The segmented control's and tab bar's type sizes: the system's, which don't follow Dynamic Type.
    private static let segmentSize: CGFloat = 13
    private static let tabSize: CGFloat = 11

    /// A bar button's title: the serif at the body size.
    private static var barButtonFont: UIFont { BrandFont.uiFont(size: BrandFont.size(.body)) }

    /// The tab bar's appearance: the system's background, every layout's labels in the serif.
    private static func tabBar() -> UITabBarAppearance {
        let appearance = UITabBarAppearance()
        appearance.configureWithDefaultBackground()
        let title: [NSAttributedString.Key: Any] = [.font: BrandFont.uiFont(size: tabSize)]
        for layout in [appearance.stackedLayoutAppearance, appearance.inlineLayoutAppearance, appearance.compactInlineLayoutAppearance] {
            layout.normal.titleTextAttributes = title
            layout.selected.titleTextAttributes = title
        }
        return appearance
    }

    /// A navigation bar's appearance: `brandCanvas` with no hairline once content scrolls under it (what
    /// `toolbarBackground(Color.brandCanvas)` gave), none at the scroll edge, titles in the Bold serif and in ink, and its
    /// buttons in the serif.
    private static func navigationBar(transparent: Bool) -> UINavigationBarAppearance {
        let appearance = UINavigationBarAppearance()
        if transparent {
            appearance.configureWithTransparentBackground()
        } else {
            appearance.configureWithDefaultBackground()
            appearance.backgroundEffect = nil
            appearance.backgroundColor = .brandToken(.canvas)
            appearance.shadowColor = nil
        }
        let ink = UIColor.brandToken(.ink)
        appearance.titleTextAttributes = [.font: BrandFont.uiFont(size: BrandFont.size(.headline), bold: true), .foregroundColor: ink]
        // The large title follows Dynamic Type, as the system's does; the inline title keeps its size, as the system's does.
        appearance.largeTitleTextAttributes = [.font: BrandFont.uiFont(style: .largeTitle, bold: true), .foregroundColor: ink]
        let buttons = UIBarButtonItemAppearance(style: .plain)
        let done = UIBarButtonItemAppearance(style: .done)
        for state in [buttons.normal, buttons.highlighted, buttons.disabled, buttons.focused] {
            state.titleTextAttributes = [.font: barButtonFont]
        }
        for state in [done.normal, done.highlighted, done.disabled, done.focused] {
            state.titleTextAttributes = [.font: BrandFont.uiFont(size: BrandFont.size(.body), bold: true)]
        }
        appearance.buttonAppearance = buttons
        appearance.backButtonAppearance = buttons
        appearance.doneButtonAppearance = done
        return appearance
    }
}

extension UIColor {
    /// A brand colour that follows the appearance, for UIKit.
    static func brandToken(_ token: BrandToken) -> UIColor {
        UIColor { traits in
            let value = traits.userInterfaceStyle == .dark ? token.dark : token.light
            return UIColor(red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                           blue: CGFloat(value & 0xFF) / 255, alpha: 1)
        }
    }
}
