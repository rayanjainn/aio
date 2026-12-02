import SwiftUI

extension View {
    /// Real Liquid Glass on macOS 26+, system material before that.
    /// Themes (Settings → Appearance): Graphite is the original look, Frost is lighter and milkier, Ink is deep
    /// and quiet. All monochrome; they only change how much the glass is tinted.
    @ViewBuilder
    func cortexGlass<S: Shape>(in shape: S, darken: Double = 0) -> some View {
        let theme = Prefs.shared.theme
        let d = theme == "frost" ? darken * 0.35 : theme == "ink" ? min(0.85, darken + 0.28) : darken
        let tint: Color = theme == "frost" ? Color.white.opacity(0.10) : Color.black.opacity(d)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self.glassEffect(d > 0 || theme == "frost" ? Glass.regular.tint(tint) : Glass.regular, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape).background(tint, in: shape)
        }
        #else
        self.background(.ultraThinMaterial, in: shape).background(tint, in: shape)
        #endif
    }
}
