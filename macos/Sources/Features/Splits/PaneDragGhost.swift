import AppKit
import SwiftUI

/// The small card that follows the pointer during a pane drag: the pane in
/// miniature, held where it was grabbed. Over a pane header it fades out —
/// the drop slot opening in the header shows where it goes instead.
///
/// It is a card rather than a scaled snapshot because a snapshot alone is
/// nearly nothing. A pane's background is drawn by the card behind it, not by
/// the surface, so a terminal's snapshot holds only its glyphs: a fresh pane
/// measured 97% transparent, and at drag size that is one faint line. The
/// ghost supplies what the snapshot lacks — the pane's background, its title,
/// a rim and a shadow — so it reads as a pane whatever is in it, and a pane
/// whose content can't be captured (a web view) still gets a card.
enum PaneDragGhost {
    /// The card is the pane in miniature, about this wide whatever the
    /// pane's size (and at most `maxScale` of it): it marks the drag, and
    /// must not hide the targets under it.
    static let width: CGFloat = 180
    static let maxScale: CGFloat = 0.45

    /// A snapshot, not the whole pane: the header and the top of the
    /// content, cropped to a landscape card at most this tall for its width.
    static let maxAspect: CGFloat = 0.62

    /// A sliver of a pane still gets a card big enough to read.
    static let minSize = CGSize(width: 90, height: 56)

    static let titleHeight: CGFloat = 18
    static let cornerRadius: CGFloat = 8

    /// Room around the card in the image, for its shadow.
    static let margin: CGFloat = 10

    /// The pane scaled to `width` and cropped to `maxAspect`, held to
    /// `minSize`.
    static func cardSize(for paneSize: CGSize) -> CGSize {
        guard paneSize.width > 0, paneSize.height > 0 else { return minSize }
        let scale = Swift.min(maxScale, width / paneSize.width)
        return CGSize(
            width: Swift.max(minSize.width, paneSize.width * scale),
            height: Swift.max(minSize.height, Swift.min(paneSize.height, paneSize.width * maxAspect) * scale))
    }

    /// Where on the card the pane was grabbed: `point` in a pane drawn at
    /// `paneRect` (both in screen points, y up), as a point from the card's
    /// top left, held inside the card.
    static func grab(point: CGPoint, paneRect: CGRect) -> CGPoint {
        let card = cardSize(for: paneRect.size)
        guard paneRect.width > 0 else { return CGPoint(x: card.width / 2, y: titleHeight / 2) }
        let scale = card.width / paneRect.width
        return CGPoint(
            x: Swift.min(Swift.max((point.x - paneRect.minX) * scale, 0), card.width),
            y: Swift.min(Swift.max((paneRect.maxY - point.y) * scale, 0), card.height))
    }

    /// Where the image goes for a pointer at `pointer`, in a non-flipped
    /// view: the point that was grabbed (`grab`, from the card's top left)
    /// stays under the pointer. Without one, the card is held by the middle
    /// of its title strip, as a window is held by its titlebar.
    static func frame(imageSize: CGSize, pointer: CGPoint, grab: CGPoint? = nil) -> CGRect {
        let grab = grab ?? CGPoint(x: imageSize.width / 2 - margin, y: titleHeight / 2)
        return CGRect(
            x: pointer.x - margin - grab.x,
            y: pointer.y - imageSize.height + margin + grab.y,
            width: imageSize.width,
            height: imageSize.height)
    }

    /// `image` drawn at `alpha`, for the card fading as it goes over a header.
    static func faded(_ image: NSImage, alpha: CGFloat) -> NSImage {
        NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: alpha)
            return true
        }
    }

    /// The card for a pane, or nil when the pane is not mounted and there is
    /// nothing to say what it looks like.
    @MainActor
    static func image(for pane: PaneView) -> NSImage? {
        guard pane.contentView.window != nil else { return nil }
        return image(
            paneSize: pane.contentView.bounds.size,
            title: pane.displayLabel,
            content: pane.dragSnapshot,
            background: background(of: pane))
    }

    @MainActor
    private static func background(of pane: PaneView) -> NSColor {
        guard let surface = pane.surfaceView else { return .windowBackgroundColor }
        return NSColor(surface.backgroundColor ?? surface.derivedConfig.backgroundColor)
    }

    static func image(paneSize: CGSize, title: String, content: NSImage?, background: NSColor) -> NSImage {
        let card = cardSize(for: paneSize)
        let size = CGSize(width: card.width + margin * 2, height: card.height + margin * 2)
        let fill = background.usingColorSpace(.sRGB)?.withAlphaComponent(1) ?? background
        return NSImage(size: size, flipped: false) { _ in
            let rect = CGRect(origin: CGPoint(x: margin, y: margin), size: card)
            let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)

            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.4)
            shadow.shadowBlurRadius = 6
            shadow.shadowOffset = NSSize(width: 0, height: -2)
            shadow.set()
            fill.setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()

            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            let body = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - titleHeight)
            if let content { drawContent(content, in: body) }
            drawTitle(title, in: CGRect(x: rect.minX, y: body.maxY, width: rect.width, height: titleHeight), over: fill)
            NSGraphicsContext.restoreGraphicsState()

            (fill.isLightColor ? NSColor.black : NSColor.white).withAlphaComponent(0.18).setStroke()
            path.lineWidth = 1
            path.stroke()
            return true
        }
    }

    /// The pane's content as it sits in the pane: from the top left, where a
    /// fresh terminal's prompt is, covering the body.
    private static func drawContent(_ content: NSImage, in body: CGRect) {
        guard content.size.width > 0, content.size.height > 0 else { return }
        let scale = Swift.max(body.width / content.size.width, body.height / content.size.height)
        let size = CGSize(width: content.size.width * scale, height: content.size.height * scale)
        NSGraphicsContext.current?.imageInterpolation = .high
        content.draw(
            in: CGRect(x: body.minX, y: body.maxY - size.height, width: size.width, height: size.height),
            from: .zero,
            operation: .sourceOver,
            fraction: 1)
    }

    private static func drawTitle(_ title: String, in strip: CGRect, over fill: NSColor) {
        let light = fill.isLightColor
        (light ? NSColor.black : NSColor.white).withAlphaComponent(0.1).setFill()
        strip.fill()

        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: (light ? NSColor.black : NSColor.white).withAlphaComponent(0.85),
            .paragraphStyle: style,
        ]
        let text = NSAttributedString(string: title, attributes: attributes)
        let height = text.size().height
        text.draw(in: CGRect(
            x: strip.minX + 8,
            y: strip.midY - height / 2,
            width: strip.width - 16,
            height: height))
    }
}
