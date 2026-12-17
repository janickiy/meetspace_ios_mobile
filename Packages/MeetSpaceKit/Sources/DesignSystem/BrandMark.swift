import SwiftUI

/// Цветной фирменный знак из MeetSpace-Icons.zip.
public struct BrandMark: View {
    /// Создаёт векторный фирменный знак MeetSpace.
    public init() {}

    public var body: some View {
        Image("BrandMark", bundle: .module)
            .resizable()
            .scaledToFit()
            .accessibilityHidden(true)
    }
}
