import SwiftUI

struct MarketIndicatorIcon: View {
    enum Kind {
        case gold, silver, copper, crudeOil, naturalGas, corn, cattle, feederCattle, hogs
        case volatility, yield, currencyPair

        init?(symbol: String) {
            switch symbol.uppercased() {
            case "GC1!": self = .gold
            case "SI1!": self = .silver
            case "HG1!": self = .copper
            case "CL1!": self = .crudeOil
            case "NG1!": self = .naturalGas
            case "ZC1!": self = .corn
            case "LE1!": self = .cattle
            case "GF1!": self = .feederCattle
            case "HE1!": self = .hogs
            case "^VIX": self = .volatility
            case "^TNX", "JP10Y", "KR10Y": self = .yield
            case "USDCNY", "USDJPY", "USDKRW": self = .currencyPair
            default: return nil
            }
        }

        var label: String {
            switch self {
            case .gold: "黄金"
            case .silver: "白银"
            case .copper: "铜"
            case .crudeOil: "原油"
            case .naturalGas: "天然气"
            case .corn: "玉米"
            case .cattle: "活牛"
            case .feederCattle: "育肥牛"
            case .hogs: "瘦肉猪"
            case .volatility: "VIX 波动率"
            case .yield: "国债收益率"
            case .currencyPair: "汇率"
            }
        }

        var colors: (ink: Color, highlight: Color) {
            switch self {
            case .gold: (Color(red: 0.72, green: 0.37, blue: 0.08), Color(red: 0.99, green: 0.74, blue: 0.25))
            case .silver: (Color(red: 0.34, green: 0.44, blue: 0.55), Color(red: 0.75, green: 0.82, blue: 0.90))
            case .copper: (Color(red: 0.66, green: 0.31, blue: 0.21), Color(red: 1, green: 0.63, blue: 0.42))
            case .crudeOil: (Color(red: 0.18, green: 0.31, blue: 0.37), Color(red: 0.56, green: 0.77, blue: 0.81))
            case .naturalGas: (Color(red: 0.20, green: 0.37, blue: 0.73), Color(red: 0.48, green: 0.72, blue: 1))
            case .corn: (Color(red: 0.25, green: 0.49, blue: 0.25), Color(red: 0.99, green: 0.74, blue: 0.28))
            case .cattle: (Color(red: 0.51, green: 0.34, blue: 0.26), Color(red: 0.81, green: 0.63, blue: 0.49))
            case .feederCattle: (Color(red: 0.24, green: 0.47, blue: 0.37), Color(red: 0.62, green: 0.79, blue: 0.63))
            case .hogs: (Color(red: 0.62, green: 0.28, blue: 0.39), Color(red: 0.93, green: 0.65, blue: 0.73))
            case .volatility: (Color(red: 0.36, green: 0.25, blue: 0.57), Color(red: 0.69, green: 0.59, blue: 0.90))
            case .yield: (Color(red: 0.18, green: 0.33, blue: 0.56), Color(red: 0.61, green: 0.76, blue: 0.95))
            case .currencyPair: (Color(red: 0.17, green: 0.44, blue: 0.40), Color(red: 0.55, green: 0.79, blue: 0.72))
            }
        }
    }

    let kind: Kind
    let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    private var lineColor: Color {
        colorScheme == .dark ? kind.colors.highlight : kind.colors.ink
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.27)
        Canvas { context, dimensions in
            var context = context
            context.scaleBy(x: dimensions.width / 24, y: dimensions.height / 24)
            draw(in: context)
        }
        .frame(width: size, height: size)
        .background(lineColor.opacity(colorScheme == .dark ? 0.15 : 0.09), in: shape)
        .overlay { shape.strokeBorder(lineColor.opacity(0.13), lineWidth: 0.5) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(kind.label)标识")
    }

    private func draw(in context: GraphicsContext) {
        switch kind {
        case .gold, .silver:
            drawIngots(in: context)
        case .copper:
            drawCopperCoil(in: context)
        case .crudeOil:
            drawOilBarrel(in: context)
        case .naturalGas:
            drawFlame(in: context)
        case .corn:
            drawCorn(in: context)
        case .cattle, .feederCattle:
            drawCattle(in: context)
        case .hogs:
            drawHog(in: context)
        case .volatility:
            drawVolatilityDial(in: context)
        case .yield:
            drawBond(in: context)
        case .currencyPair:
            drawExchangeArrows(in: context)
        }
    }

    private func drawIngots(in context: GraphicsContext) {
        let (ink, highlight) = kind.colors
        for (x, y) in [(7.6, 5.0), (3.0, 11.9), (12.1, 11.9)] {
            let top = polygon([point(x, y + 3.2), point(x + 1.6, y), point(x + 7.1, y), point(x + 8.9, y + 3.2)])
            context.fill(top, with: .color(highlight))
            let front = polygon([point(x, y + 3.2), point(x + 8.9, y + 3.2), point(x + 8.5, y + 5.9), point(x + 0.4, y + 5.9)])
            context.fill(front, with: .color(ink))
            stroke([point(x + 2.6, y + 1.2), point(x + 5.8, y + 1.2)], in: context, color: .white.opacity(0.75), width: 0.8)
        }
    }

    private func drawVolatilityDial(in context: GraphicsContext) {
        let dial = Path { path in
            path.addArc(center: point(12, 15.0), radius: 7.4, startAngle: .degrees(181),
                        endAngle: .degrees(359), clockwise: false)
        }
        let weight = StrokeStyle(lineWidth: 1.9, lineCap: .round)
        context.stroke(dial.trimmedPath(from: 0, to: 0.60), with: .color(lineColor.opacity(0.39)), style: weight)
        context.stroke(dial.trimmedPath(from: 0.70, to: 1), with: .color(lineColor), style: weight)
        stroke([point(12, 15.0), point(15.8, 10.5)], in: context, color: lineColor, width: 1.65)
        context.fill(ellipse(x: 10.3, y: 13.3, width: 3.4, height: 3.4), with: .color(lineColor))
    }

    private func drawOilBarrel(in context: GraphicsContext) {
        let (ink, highlight) = kind.colors
        let body = Path(roundedRect: CGRect(x: 6.4, y: 6.0, width: 11.2, height: 13.5), cornerRadius: 2.2)
        context.fill(body, with: .color(ink))
        context.fill(ellipse(x: 6.4, y: 4.2, width: 11.2, height: 4.3), with: .color(highlight))
        for y in [9.8, 15.6] {
            stroke([point(6.9, y), point(17.1, y)], in: context, color: highlight.opacity(0.75), width: 1.15)
        }
        context.fill(ellipse(x: 10.4, y: 11.5, width: 3.2, height: 2.5), with: .color(highlight))
    }

    private func drawCopperCoil(in context: GraphicsContext) {
        let (ink, highlight) = kind.colors
        for (index, y) in [7.0, 9.9, 12.8].enumerated().reversed() {
            let hoop = ellipse(x: 5.2, y: y, width: 13.6, height: 5.7)
            context.stroke(hoop, with: .color(index == 0 ? highlight : ink), lineWidth: 1.9)
        }
    }

    private func drawFlame(in context: GraphicsContext) {
        let flame = Path { path in
            path.move(to: point(12, 19.5))
            path.addCurve(to: point(9.8, 9.8), control1: point(5.2, 19.5), control2: point(5.2, 13.1))
            path.addQuadCurve(to: point(12.5, 4.3), control: point(12.7, 7.7))
            path.addQuadCurve(to: point(15.0, 10.9), control: point(16.4, 7.3))
            path.addQuadCurve(to: point(17.0, 9.8), control: point(16.2, 10.7))
            path.addQuadCurve(to: point(12, 19.5), control: point(20.9, 18.5))
            path.closeSubpath()
        }
        context.fill(flame, with: .color(kind.colors.ink))
        let core = Path { path in
            path.move(to: point(12.8, 18.6))
            path.addQuadCurve(to: point(12.2, 12.0), control: point(8.2, 17.8))
            path.addQuadCurve(to: point(12.8, 18.6), control: point(16.7, 17.3))
            path.closeSubpath()
        }
        context.fill(core, with: .color(kind.colors.highlight))
    }

    private func drawCorn(in context: GraphicsContext) {
        let (ink, highlight) = kind.colors
        context.fill(Path(roundedRect: CGRect(x: 8.0, y: 4.1, width: 7.9, height: 14.4), cornerRadius: 3.9), with: .color(highlight))
        for y in [7.5, 10.1, 12.7] {
            stroke([point(9.7, y), point(14.4, y)], in: context, color: .white.opacity(0.8), width: 0.9)
        }
        let husk = Path { path in
            path.move(to: point(12, 20))
            path.addQuadCurve(to: point(5.1, 10.5), control: point(5.4, 17.3))
            path.addQuadCurve(to: point(12, 15.4), control: point(9.5, 11.4))
            path.addQuadCurve(to: point(18.9, 10.5), control: point(14.5, 11.4))
            path.addQuadCurve(to: point(12, 20), control: point(18.6, 17.3))
            path.closeSubpath()
        }
        context.fill(husk, with: .color(ink))
    }

    private func drawCattle(in context: GraphicsContext) {
        let (ink, highlight) = kind.colors
        let horns = Path { path in
            path.move(to: point(3.9, 5.6))
            path.addQuadCurve(to: point(9.1, 9.6), control: point(5.3, 9.0))
            path.move(to: point(20.1, 5.6))
            path.addQuadCurve(to: point(14.9, 9.6), control: point(18.7, 9.0))
        }
        context.stroke(horns, with: .color(lineColor), style: StrokeStyle(lineWidth: 1.65, lineCap: .round))
        context.fill(Path(roundedRect: CGRect(x: 7.3, y: 7.4, width: 9.4, height: 10.8), cornerRadius: 3.8), with: .color(ink))
        context.fill(Path(roundedRect: CGRect(x: 7.8, y: 13.8, width: 8.4, height: 5.1), cornerRadius: 2.4), with: .color(highlight))
    }

    private func drawHog(in context: GraphicsContext) {
        let (ink, highlight) = kind.colors
        context.fill(polygon([point(5.8, 9.0), point(6.4, 4.8), point(10.1, 7.2)]), with: .color(ink))
        context.fill(polygon([point(18.2, 9.0), point(17.6, 4.8), point(13.9, 7.2)]), with: .color(ink))
        context.fill(ellipse(x: 5.1, y: 6.9, width: 13.8, height: 12.1), with: .color(highlight))
        context.fill(ellipse(x: 8.5, y: 12.8, width: 7.0, height: 4.0), with: .color(ink))
        for x in [10.0, 12.7] {
            context.fill(ellipse(x: x, y: 14.1, width: 1.3, height: 1.3), with: .color(highlight))
        }
    }

    private func drawBond(in context: GraphicsContext) {
        let page = polygon([point(6.3, 4.0), point(14.5, 4.0), point(18, 7.5), point(18, 20), point(6.3, 20)])
        context.fill(page, with: .color(kind.colors.highlight.opacity(0.70)))
        stroke([point(14.5, 4.5), point(14.5, 7.6), point(17.5, 7.6)], in: context, color: kind.colors.ink, width: 1.0)
        stroke([point(8.5, 10.0), point(15.7, 10.0)], in: context, color: kind.colors.ink, width: 1.3)
        stroke([point(8.5, 13.0), point(12.6, 13.0)], in: context, color: kind.colors.ink, width: 1.3)
        context.fill(ellipse(x: 13.3, y: 14.6, width: 3.4, height: 3.4), with: .color(kind.colors.ink))
    }

    private func drawExchangeArrows(in context: GraphicsContext) {
        stroke([point(5.1, 8.8), point(18.4, 8.8)], in: context, color: lineColor, width: 1.65)
        stroke([point(15.0, 5.6), point(18.4, 8.8), point(15.0, 12.0)], in: context, color: lineColor, width: 1.65)
        stroke([point(18.9, 15.2), point(5.6, 15.2)], in: context, color: lineColor, width: 1.65)
        stroke([point(9.0, 12.0), point(5.6, 15.2), point(9.0, 18.4)], in: context, color: lineColor, width: 1.65)
    }

    private func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: x, y: y)
    }

    private func ellipse(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: x, y: y, width: width, height: height))
    }

    private func polygon(_ points: [CGPoint]) -> Path {
        Path { path in
            path.addLines(points)
            path.closeSubpath()
        }
    }

    private func stroke(_ points: [CGPoint], in context: GraphicsContext, color: Color, width: CGFloat) {
        let path = Path { $0.addLines(points) }
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }
}
