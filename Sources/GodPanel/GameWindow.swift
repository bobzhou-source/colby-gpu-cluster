import SwiftUI

extension EnvironmentValues {
    /// The scene supplies its window controls without the desk needing to know AppKit.
    @Entry public var godViewMenu: AnyView? = nil
}
