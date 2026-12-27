import UIKit

/// Draws the shared core's floor plan as a picture, so the phone and the Mac show
/// the same plan and a language model that takes images gets a PNG.
enum PlanRenderer {
    static func image(_ plan: Plan) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: plan.width, height: plan.height)
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let ctx = renderer.cgContext
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            for prim in plan.prims {
                if prim.t == "text" { drawText(prim) } else { drawPoly(prim, in: ctx) }
            }
        }
    }

    private static func drawPoly(_ prim: Plan.Prim, in ctx: CGContext) {
        guard let pts = prim.pts, pts.count >= 2 else { return }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: pts[0][0], y: pts[0][1]))
        for p in pts.dropFirst() { path.addLine(to: CGPoint(x: p[0], y: p[1])) }
        let closed = prim.closed ?? true
        if closed { path.closeSubpath() }
        ctx.saveGState()
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        if closed, let fill = color(prim.fill) {
            ctx.addPath(path)
            ctx.setFillColor(fill.cgColor)
            ctx.fillPath()
        }
        if let stroke = color(prim.stroke) {
            ctx.addPath(path)
            ctx.setStrokeColor(stroke.cgColor)
            ctx.setLineWidth(prim.sw ?? 1)
            if let dash = prim.dash, !dash.isEmpty { ctx.setLineDash(phase: 0, lengths: dash.map { CGFloat($0) }) }
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private static func drawText(_ prim: Plan.Prim) {
        guard let text = prim.s, let x = prim.x, let y = prim.y else { return }
        let font = UIFont.systemFont(ofSize: prim.size ?? 14, weight: prim.bold == true ? .semibold : .regular)
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color(prim.fill) ?? .black])
        let width = string.size().width
        let left = prim.anchor == "middle" ? x - width / 2 : prim.anchor == "end" ? x - width : x
        string.draw(at: CGPoint(x: left, y: y - font.ascender))      // y is the text baseline, as in SVG
    }

    private static func color(_ hex: String?) -> UIColor? {
        guard let hex, hex.hasPrefix("#"), hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return UIColor(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}
