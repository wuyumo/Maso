import XCTest
import SwiftUI
@testable import Maso

/// Outbound share bitmaps from both render helpers, not one screen.
@MainActor
final class ShareExportCornerTests: XCTestCase {
    func testShareRendererAndFullPageBitmapUseContinuousCardCorners() throws {
        XCTAssertEqual(ShareImageRenderer.outboundCornerRadius, MasoMetrics.cornerRadiusMedium)
        XCTAssertEqual(MasoMetrics.cornerRadiusMedium, 16)

        let share = try XCTUnwrap(ShareImageRenderer.render(width: 200) {
            VStack(spacing: 0) {
                Color.red.frame(height: 110)
                Color.blue.frame(height: 110.4)
            }
        })
        let exported = try FullPageExporter.export(content: VStack(spacing: 0) {
            Color.red.frame(height: 100)
            Color.blue.frame(height: 120)
        })
        let page = try XCTUnwrap(exported.items.first as? UIImage)
        XCTAssertFalse(exported.items.contains { $0 is URL })

        XCTAssertEqual(share.size.width, 200, accuracy: 1)
        XCTAssertEqual(share.size.height, 220.4, accuracy: 1)
        XCTAssertEqual(page.size.width, 390, accuracy: 1)
        XCTAssertEqual(page.size.height, 220, accuracy: 1)
        XCTAssertEqual(share.scale, 3)
        XCTAssertEqual(page.scale, 2)

        try assertContinuousCard(share, scale: share.scale)
        try assertContinuousCard(page, scale: page.scale)

        // Share sheet callers normalize through PNG. Alpha corners have to survive that.
        let decoded = try XCTUnwrap(UIImage(data: XCTUnwrap(share.pngData())))
        let decodedBuffer = buffer(decoded)
        XCTAssertLessThan(alpha(decodedBuffer, x: 0, y: 0), 12)
        XCTAssertGreaterThan(alpha(decodedBuffer, x: decodedBuffer.w / 2, y: decodedBuffer.h / 2), 250)
    }

    private func assertContinuousCard(_ image: UIImage, scale: CGFloat) throws {
        let card = buffer(image)
        let radius = ShareImageRenderer.outboundCornerRadius
        // Deep in the cut, on every corner. A hairline or missing mask would still be opaque.
        for sample in cornerSamples(card, inset: 2, scale: scale) {
            XCTAssertLessThan(sample, 20, "corner inset 2pt")
        }
        // Inside a 16pt squircle, still outside a display-radius (~55pt) corner.
        for sample in cornerSamples(card, inset: radius, scale: scale) {
            XCTAssertGreaterThan(sample, 240, "diagonal at the card radius stays inside")
        }
        // Straight edges, including a fractional bottom seam, stay opaque.
        for point in edgeMidpoints(card) {
            XCTAssertGreaterThan(alpha(card, x: point.0, y: point.1), 200, "straight edge stays opaque")
        }

        let inset = max(1, card.h / 10)
        let top = color(card, x: card.w / 2, y: inset)
        let bottom = color(card, x: card.w / 2, y: card.h - 1 - inset)
        XCTAssertGreaterThan(top.r, top.b + 80, "top of the export stays the top color")
        XCTAssertGreaterThan(bottom.b, bottom.r + 80, "bottom of the export stays the bottom color")

        let continuous = try mask(.continuous, size: image.size, scale: image.scale, radius: radius)
        let circular = try mask(.circular, size: image.size, scale: image.scale, radius: radius)
        let cont = buffer(continuous)
        let circ = buffer(circular)
        XCTAssertEqual(cont.w, card.w)
        XCTAssertEqual(cont.h, card.h)
        XCTAssertEqual(circ.w, card.w)
        XCTAssertEqual(circ.h, card.h)

        var maxDelta = 0
        var at = 0
        let count = card.w * card.h
        for index in 0..<count {
            let delta = abs(Int(cont.bytes[index * 4 + 3]) - Int(circ.bytes[index * 4 + 3]))
            if delta > maxDelta {
                maxDelta = delta
                at = index
            }
        }
        XCTAssertGreaterThan(maxDelta, 60, "continuous and circular \(radius)pt corners must differ")
        let exportAlpha = Int(card.bytes[at * 4 + 3])
        let continuousAlpha = Int(cont.bytes[at * 4 + 3])
        let circularAlpha = Int(circ.bytes[at * 4 + 3])
        XCTAssertLessThanOrEqual(abs(exportAlpha - continuousAlpha), 30)
        XCTAssertGreaterThan(abs(exportAlpha - circularAlpha), 40)
    }

    private func mask(_ style: RoundedCornerStyle, size: CGSize, scale: CGFloat, radius: CGFloat) throws -> UIImage {
        let renderer = ImageRenderer(content:
            RoundedRectangle(cornerRadius: radius, style: style)
                .fill(Color.white)
                .frame(width: size.width, height: size.height)
        )
        renderer.scale = scale
        renderer.proposedSize = ProposedViewSize(width: size.width, height: size.height)
        renderer.isOpaque = false
        return try XCTUnwrap(renderer.uiImage)
    }

    private struct RGBA {
        let w: Int
        let h: Int
        let bytes: [UInt8]
    }

    /// Row 0 is the top, matching ShareImageRenderer's upright bitmap.
    private func buffer(_ image: UIImage) -> RGBA {
        let scale = image.scale > 0 ? image.scale : 1
        let w = max(1, Int((image.size.width * scale).rounded()))
        let h = max(1, Int((image.size.height * scale).rounded()))
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let drew = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: info) else { return false }
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(ctx)
            image.draw(in: CGRect(x: 0, y: 0, width: image.size.width, height: image.size.height))
            UIGraphicsPopContext()
            return true
        }
        XCTAssertTrue(drew)
        return RGBA(w: w, h: h, bytes: bytes)
    }

    private func alpha(_ image: RGBA, x: Int, y: Int) -> Int {
        Int(image.bytes[(y * image.w + x) * 4 + 3])
    }

    private func color(_ image: RGBA, x: Int, y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
        let i = (y * image.w + x) * 4
        return (Int(image.bytes[i]), Int(image.bytes[i + 1]), Int(image.bytes[i + 2]), Int(image.bytes[i + 3]))
    }

    private func cornerSamples(_ image: RGBA, inset points: CGFloat, scale: CGFloat) -> [Int] {
        let ix = max(0, min(image.w / 2 - 1, Int((points * scale).rounded())))
        let iy = max(0, min(image.h / 2 - 1, Int((points * scale).rounded())))
        return [
            alpha(image, x: ix, y: iy),
            alpha(image, x: image.w - 1 - ix, y: iy),
            alpha(image, x: ix, y: image.h - 1 - iy),
            alpha(image, x: image.w - 1 - ix, y: image.h - 1 - iy)
        ]
    }

    private func edgeMidpoints(_ image: RGBA) -> [(Int, Int)] {
        [(image.w / 2, 0), (image.w / 2, image.h - 1), (0, image.h / 2), (image.w - 1, image.h / 2)]
    }
}
