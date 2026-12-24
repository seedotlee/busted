import AppKit

enum StatusIcon {
    case monitoring, paused, warning

    func image(unreadDot: Bool = false) -> NSImage {
        let showDot = unreadDot && self != .paused
        let image = NSImage(size: NSSize(width: showDot ? 23 : 18, height: 18), flipped: false) { _ in
            // Draw an alpha mask, not a themed color. AppKit tints status templates.
            NSColor.black.setStroke()
            NSColor.black.setFill()

            let frame = NSBezierPath()
            frame.lineWidth = 1.25
            frame.lineCapStyle = .round
            frame.lineJoinStyle = .round
            func corner(_ x: CGFloat, _ y: CGFloat, dx: CGFloat, dy: CGFloat) {
                frame.move(to: NSPoint(x: x, y: y + dy))
                frame.line(to: NSPoint(x: x, y: y))
                frame.line(to: NSPoint(x: x + dx, y: y))
            }
            corner(2.5, 15, dx: 2.5, dy: -2.5)
            corner(2.5, 3, dx: 2.5, dy: 2.5)
            corner(15.5, 3, dx: -2.5, dy: 2.5)
            if self == .monitoring { corner(15.5, 15, dx: -2.5, dy: -2.5) }
            frame.stroke()

            // A single-line monogram with a slightly larger lower bowl, like the app icon.
            let letter = NSBezierPath()
            letter.lineWidth = 1.5
            letter.lineCapStyle = .round
            letter.lineJoinStyle = .round
            letter.move(to: NSPoint(x: 6, y: 4.75))
            letter.line(to: NSPoint(x: 6, y: 13.25))
            letter.line(to: NSPoint(x: 8.75, y: 13.25))
            letter.curve(to: NSPoint(x: 8.75, y: 9.25), controlPoint1: NSPoint(x: 12, y: 13.25), controlPoint2: NSPoint(x: 12, y: 9.25))
            letter.line(to: NSPoint(x: 6, y: 9.25))
            letter.move(to: NSPoint(x: 8.75, y: 9.25))
            letter.curve(to: NSPoint(x: 9, y: 4.75), controlPoint1: NSPoint(x: 12.75, y: 9.25), controlPoint2: NSPoint(x: 12.75, y: 4.75))
            letter.line(to: NSPoint(x: 6, y: 4.75))
            letter.stroke()

            // Replace the upper-right bracket with a status mark, keeping the B visible.
            let mark = NSBezierPath()
            mark.lineWidth = 1.4
            mark.lineCapStyle = .round
            switch self {
            case .monitoring: break
            case .paused:
                for x in [CGFloat(14), CGFloat(16.5)] {
                    mark.move(to: NSPoint(x: x, y: 10.5))
                    mark.line(to: NSPoint(x: x, y: 15))
                }
            case .warning:
                mark.move(to: NSPoint(x: 15.5, y: 11.5))
                mark.line(to: NSPoint(x: 15.5, y: 15))
                NSBezierPath(ovalIn: NSRect(x: 14.65, y: 8.5, width: 1.7, height: 1.7)).fill()
            }
            mark.stroke()
            if showDot {
                NSBezierPath(ovalIn: NSRect(x: 18.5, y: 11.75, width: 4, height: 4)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
