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

/// The brand's colours for the UIKit controls SwiftUI draws through (`Picker` in the segmented style): the track on
/// `brandControl`, the chosen segment on `brandCanvas`, and the words in ink. Set once, at launch, before any is made.
@MainActor
enum BrandAppearance {
    static func apply() {
        let segmented = UISegmentedControl.appearance()
        segmented.backgroundColor = .brandToken(.control)
        segmented.selectedSegmentTintColor = .brandToken(.canvas)
        segmented.setTitleTextAttributes([.foregroundColor: UIColor.brandToken(.inkSecondary)], for: .normal)
        segmented.setTitleTextAttributes([.foregroundColor: UIColor.brandToken(.ink)], for: .selected)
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
