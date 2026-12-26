import SwiftUI

extension EnvironmentValues {
    /// Whether a page made to be shown as a sheet offers the button that closes it: not in the
    /// Mac's 設定 window, where the page is one of the window's own and 關閉 would close them all.
    @Entry var showsPageCloseButton = true
}
