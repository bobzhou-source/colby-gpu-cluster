import GodWorld
import SwiftUI

/// The power bar, brushes, clock and windows of the God Box. It speaks only to the `Desk`.
public struct GodPanel: View {
    let desk: Desk
    /// The power in hand, nil for the bare hand, and the brush: the host reads them when somebody clicks in the city.
    @Binding var power: Power?; @Binding var brush: Brush
    public init(desk: Desk, power: Binding<Power?>, brush: Binding<Brush>) { self.desk = desk; _power = power; _brush = brush }
    public var body: some View { EmptyView() }
}
