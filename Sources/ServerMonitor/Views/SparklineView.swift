import ServerMonitorCore
import SwiftUI

enum TelemetryColors {
    static func usageColor(_ percent: Double) -> Color {
        switch percent {
        case ..<60: return Color(nsColor: .systemTeal)
        case 60..<85: return Color(nsColor: .systemOrange)
        default: return Color(nsColor: .systemRed)
        }
    }

    static func gpuColor(util: Double, vramPct: Double) -> Color {
        if vramPct < 10 && util < 15 {
            return Color(nsColor: .systemGreen)
        }
        let peak = max(util, vramPct)
        switch peak {
        case ..<60: return Color(nsColor: .systemBlue)
        case 60..<85: return Color(nsColor: .systemOrange)
        default: return Color(nsColor: .systemRed)
        }
    }

    static func temperatureColor(_ tempC: Double) -> Color {
        switch tempC {
        case ..<55: return Color(nsColor: .systemGreen)
        case 55..<75: return Color(nsColor: .systemOrange)
        default: return Color(nsColor: .systemRed)
        }
    }

    static func diskColor(_ usedPercent: Double) -> Color {
        switch usedPercent {
        case ..<75: return Color(nsColor: .systemGreen)
        case 75..<90: return Color(nsColor: .systemOrange)
        default: return Color(nsColor: .systemRed)
        }
    }

    static func statusColor(_ status: ConnectionStatus) -> Color {
        switch status {
        case .connected: return Color(nsColor: .systemGreen)
        case .connecting: return Color(nsColor: .systemBlue)
        case .reconnecting: return Color(nsColor: .systemOrange)
        case .offline: return Color(nsColor: .systemRed)
        case .paused, .idle: return Color(nsColor: .secondaryLabelColor)
        }
    }
}

/// Zero-animation lightweight Canvas sparkline. Only redraws when `values` changes.
struct SparklineView: View {
    let values: [Double]
    let color: Color
    var maxValue: Double = 100.0
    var height: CGFloat = 28

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            guard w > 2, h > 2 else { return }

            // Subtle baseline grid
            var midLine = Path()
            midLine.move(to: CGPoint(x: 0, y: h * 0.5))
            midLine.addLine(to: CGPoint(x: w, y: h * 0.5))
            context.stroke(midLine, with: .color(.secondary.opacity(0.12)), lineWidth: 0.75)

            guard !values.isEmpty else { return }

            let count = values.count
            let stepX: CGFloat = count > 1 ? w / CGFloat(count - 1) : 0
            let clampMax = max(1.0, maxValue)

            var points: [CGPoint] = []
            points.reserveCapacity(count)
            for i in 0..<count {
                let norm = min(1.0, max(0.0, values[i] / clampMax))
                let x = count == 1 ? w : CGFloat(i) * stepX
                let y = h - CGFloat(norm) * (h - 4) - 2
                points.append(CGPoint(x: x, y: y))
            }

            if points.count == 1 {
                let p = points[0]
                let dot = Path(ellipseIn: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5))
                context.fill(dot, with: .color(color))
                return
            }

            var linePath = Path()
            linePath.move(to: points[0])
            for pt in points.dropFirst() {
                linePath.addLine(to: pt)
            }

            var fillPath = linePath
            fillPath.addLine(to: CGPoint(x: points.last!.x, y: h))
            fillPath.addLine(to: CGPoint(x: points.first!.x, y: h))
            fillPath.closeSubpath()

            context.fill(
                fillPath,
                with: .linearGradient(
                    Gradient(colors: [color.opacity(0.28), color.opacity(0.02)]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: h)
                )
            )
            context.stroke(linePath, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))

            if let last = points.last {
                let dot = Path(ellipseIn: CGRect(x: last.x - 2.2, y: last.y - 2.2, width: 4.4, height: 4.4))
                context.fill(dot, with: .color(color))
            }
        }
        .frame(height: height)
    }
}

struct UsageBar: View {
    let percent: Double
    let color: Color
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            let fraction = min(1.0, max(0.0, percent / 100.0))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.09))
                Capsule()
                    .fill(color)
                    .frame(width: max(fraction > 0 ? 3 : 0, geo.size.width * fraction))
            }
        }
        .frame(height: height)
    }
}
