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
    }
}

/// A `Form` in the brand's surfaces, as `BrandList`.
struct BrandForm<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Form { content.listRowBackground(Color.brandCard) }
            .brandListGround()
    }
}

extension View {
    /// The ground behind a List or Form: the system's grouped background hidden, `brandCanvas` behind it (under the safe
    /// areas too), and the navigation bar on the same ground once rows scroll under it.
    func brandListGround() -> some View {
        scrollContentBackground(.hidden)
            .background(Color.brandCanvas.ignoresSafeArea())
            .toolbarBackground(Color.brandCanvas, for: .navigationBar)
    }

    /// A section header's or footer's text in the brand's secondary ink (the system's grey reads under 4.5:1 on Paper).
    func brandSectionNote() -> some View {
        foregroundStyle(Color.brandInkSecondary)
    }
}

/// The brand's colours and serif for the UIKit controls SwiftUI draws through: `Picker` in the segmented style (the track
/// on `brandControl`, the chosen segment on `brandCanvas`, the words in ink), navigation bar titles (Bold, in ink), bar
/// buttons and tab bar labels. Set once, at launch, before any is made. The bars keep the system's backgrounds: a
/// material once content scrolls under them, none at the scroll edge.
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

        let tab = UITabBarItem.appearance()
        for state in [UIControl.State.normal, .selected] {
            tab.setTitleTextAttributes([.font: BrandFont.uiFont(size: tabSize)], for: state)
        }
    }

    /// The segmented control's and tab bar's type sizes: the system's, which don't follow Dynamic Type.
    private static let segmentSize: CGFloat = 13
    private static let tabSize: CGFloat = 11

    /// A bar button's title: the serif at the body size.
    private static var barButtonFont: UIFont { BrandFont.uiFont(size: BrandFont.size(.body)) }

    /// A navigation bar's appearance: the system's background (or none, at the scroll edge), titles in the Bold serif and
    /// in ink, and its buttons in the serif.
    private static func navigationBar(transparent: Bool) -> UINavigationBarAppearance {
        let appearance = UINavigationBarAppearance()
        if transparent { appearance.configureWithTransparentBackground() } else { appearance.configureWithDefaultBackground() }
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
