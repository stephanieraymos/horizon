import SwiftUI

// Sheet toolbar buttons are `Button(title, systemImage:)` plus this style, and they
// always show their WORDS (Cancel, Save, Done) on iPhone, iPad and Mac.
// Measured on the iPhone Duo (iOS 27.1 sim, 2026-12-08): `.titleAndIcon` (what
// AppShellKit's `toolbarTextStyle()` uses on iOS) is drawn as the bare symbol, an X and
// a checkmark circle, in BOTH the folded vertical strip and the unfolded sheet top bar.
// So the title is forced everywhere; the symbol stays on the Button for accessibility.
// Never the symbol alone: an unlabeled X or checkmark on a sheet was a regression.
extension View {
    func horizonToolbarLabel() -> some View {
        labelStyle(.titleOnly)
    }
}
