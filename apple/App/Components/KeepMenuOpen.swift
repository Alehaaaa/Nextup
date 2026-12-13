import SwiftUI

extension View {
    /// `.menuActionDismissBehavior(.disabled)` is unavailable on macOS.
    @ViewBuilder func keepMenuOpen() -> some View {
        #if os(macOS)
        self
        #else
        self.menuActionDismissBehavior(.disabled)
        #endif
    }
}
