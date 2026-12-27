import SwiftUI

/// The three icons of the player's control bar that SF Symbols has no distinct picture for. Drawn on a 24-unit square.
public struct PlayerGlyph: View {
    public enum Kind: Sendable { case picture, danmaku, subtitle }

    private let kind: Kind
    private let size: CGFloat

    public init(_ kind: Kind, size: CGFloat = 18) {
        self.kind = kind
        self.size = size
    }

    public var body: some View {
        let unit = size / 24
        ZStack {
            Outline(kind: kind)
                .stroke(style: StrokeStyle(lineWidth: 1.8 * unit, lineCap: .round, lineJoin: .round))
            switch kind {
            case .picture: Spark().fill()
            case .danmaku: Text(verbatim: "弹").font(.system(size: 11.5 * unit, weight: .semibold)).fixedSize()
            case .subtitle: EmptyView()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private struct Outline: Shape {
        let kind: Kind

        func path(in rect: CGRect) -> Path {
            var path = Path()
            switch kind {
            case .picture:
                path.move(to: CGPoint(x: 13, y: 5))
                path.addArc(tangent1End: CGPoint(x: 3, y: 5), tangent2End: CGPoint(x: 3, y: 19), radius: 3)
                path.addArc(tangent1End: CGPoint(x: 3, y: 19), tangent2End: CGPoint(x: 21, y: 19), radius: 3)
                path.addArc(tangent1End: CGPoint(x: 21, y: 19), tangent2End: CGPoint(x: 21, y: 12), radius: 3)
                path.addLine(to: CGPoint(x: 21, y: 12))
                path.addLines([CGPoint(x: 3.5, y: 16.5), CGPoint(x: 8, y: 12), CGPoint(x: 12, y: 16),
                               CGPoint(x: 14.5, y: 13.5), CGPoint(x: 19, y: 18)])
            case .danmaku, .subtitle:
                path.addRoundedRect(in: CGRect(x: 2.5, y: 4.5, width: 19, height: 15),
                                    cornerSize: CGSize(width: 3.5, height: 3.5))
                if kind == .subtitle {
                    path.addLines([CGPoint(x: 6.5, y: 15.5), CGPoint(x: 12.5, y: 15.5)])
                    path.addLines([CGPoint(x: 15.5, y: 15.5), CGPoint(x: 17.5, y: 15.5)])
                }
            }
            return path.applying(CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 24))
        }
    }

    private struct Spark: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.addLines([CGPoint(x: 18.5, y: 2.5), CGPoint(x: 19.5, y: 5), CGPoint(x: 22, y: 6), CGPoint(x: 19.5, y: 7),
                           CGPoint(x: 18.5, y: 9.5), CGPoint(x: 17.5, y: 7), CGPoint(x: 15, y: 6), CGPoint(x: 17.5, y: 5)])
            path.closeSubpath()
            return path.applying(CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 24))
        }
    }
}
