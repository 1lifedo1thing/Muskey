import CoreGraphics

/// Crops the black bars that video thumbnails carry above and below the picture (letterbox) or beside it (pillarbox),
/// then crops what is left to a centred square, so a cover fills every square and circle it is shown in.
///
/// A cover that is dark on purpose keeps its edges: a bar must be near black along its whole length, end at a clear
/// edge, come with a bar of about the same size on the opposite side, and leave at least 30% of the picture. Black on
/// all four sides is left alone, since video thumbnails have bars on two sides and framed covers on four.
enum CoverTrim {
    /// Bars in pixels of the image.
    struct Bars: Equatable, Sendable {
        var top = 0, bottom = 0, left = 0, right = 0

        var isEmpty: Bool { top == 0 && bottom == 0 && left == 0 && right == 0 }
    }

    /// The longest side of the copy that is measured. Bars are wide, so a small copy finds them as well as the full
    /// image would, in a fraction of the time.
    static let sampleSide = 192
    /// A pixel is part of a bar when none of its channels is above this.
    static let darkLevel: UInt8 = 34
    /// A pixel past a bar's edge counts as picture when its brightest channel is at least this.
    static let pictureLevel: UInt8 = 56
    /// Share of a row's pixels that may be lighter than a bar, for the noise of JPEG compression.
    static let noise = 0.015
    /// Share of the first rows past a bar that must be picture for the bar to end at a clear edge.
    static let edgeShare = 0.3
    static let minimumBar = 0.03
    static let minimumKept = 0.3
    /// How much the two bars of a pair may differ, as a share of the side.
    static let pairTolerance = 0.04

    /// The cover without its bars, cropped to a centred square. Nil when it is already a square without bars.
    static func filled(_ image: CGImage) -> CGImage? {
        let bars = bars(in: image)
        let width = image.width - bars.left - bars.right, height = image.height - bars.top - bars.bottom
        guard width > 0, height > 0, !(bars.isEmpty && width == height) else { return nil }
        let side = min(width, height)
        let rect = CGRect(x: bars.left + (width - side) / 2, y: bars.top + (height - side) / 2, width: side, height: side)
        return image.cropping(to: rect)
    }

    static func bars(in image: CGImage) -> Bars {
        guard image.width > 8, image.height > 8 else { return Bars() }
        let scale = min(1, Double(sampleSide) / Double(max(image.width, image.height)))
        let w = max(8, Int((Double(image.width) * scale).rounded())), h = max(8, Int((Double(image.height) * scale).rounded()))
        guard let pixels = Pixels(image, width: w, height: h) else { return Bars() }

        // Rows first, over the whole width, then columns between the bars that the rows found.
        let rows = pair(count: h, length: w) { i, j in pixels.max(x: j, y: i) }
        let top = rows?.0 ?? 0, bottom = rows?.1 ?? 0
        let kept = h - top - bottom
        let columns = pair(count: w, length: kept) { i, j in pixels.max(x: i, y: top + j) }
        // Black on all four sides is a frame that belongs to the design, like a border around an emblem.
        if rows != nil, columns != nil { return Bars() }

        // Each trimmed side loses one more measured pixel, for the row that blends the bar into the picture.
        func full(_ n: Int, _ side: Int, _ measured: Int) -> Int {
            n == 0 ? 0 : min(side / 2, Int((Double(n + 1) * Double(side) / Double(measured)).rounded(.up)))
        }
        return Bars(top: full(top, image.height, h), bottom: full(bottom, image.height, h),
                    left: full(columns?.0 ?? 0, image.width, w), right: full(columns?.1 ?? 0, image.width, w))
    }

    /// Bars at both ends of `count` lines of `length` pixels, where `value(line, i)` is a pixel's brightest channel.
    /// Nil unless both ends have a bar of about the same size that ends at a clear edge.
    private static func pair(count: Int, length: Int, value: (Int, Int) -> UInt8) -> (Int, Int)? {
        guard count > 8, length > 0 else { return nil }
        let allowed = Int(Double(length) * noise)
        func isBar(_ line: Int) -> Bool {
            var light = 0
            for i in 0 ..< length where value(line, i) > darkLevel {
                light += 1
                if light > allowed { return false }
            }
            return true
        }
        func isEdge(_ lines: [Int]) -> Bool {
            lines.contains { line in
                var picture = 0
                for i in 0 ..< length where value(line, i) >= pictureLevel { picture += 1 }
                return Double(picture) >= Double(length) * edgeShare
            }
        }
        var start = 0
        while start < count, isBar(start) { start += 1 }
        var end = 0
        while end < count - start, isBar(count - 1 - end) { end += 1 }

        let least = max(2, Int((Double(count) * minimumBar).rounded(.up)))
        guard start >= least, end >= least,
              abs(start - end) <= max(2, Int(Double(count) * pairTolerance)),
              Double(count - start - end) >= Double(count) * minimumKept
        else { return nil }
        // The first rows of picture on each side, a few deep, in case the first one is a soft blend.
        let inside = count - start - end
        let after = (0 ..< min(3, inside)).map { start + $0 }
        let before = (0 ..< min(3, inside)).map { count - 1 - end - $0 }
        guard isEdge(after), isEdge(before) else { return nil }
        return (start, end)
    }

    /// A small RGBA copy of the image, read pixel by pixel.
    private struct Pixels {
        let data: [UInt8]
        let width: Int

        init?(_ image: CGImage, width: Int, height: Int) {
            var data = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                else { return false }
                context.interpolationQuality = .medium
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else { return nil }
            self.data = data
            self.width = width
        }

        /// The brightest channel of a pixel, with y counted from the top.
        func max(x: Int, y: Int) -> UInt8 {
            let i = (y * width + x) * 4
            return Swift.max(data[i], data[i + 1], data[i + 2])
        }
    }
}
