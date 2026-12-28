import AppKit
import CoreText
import SwiftUI

/// Lyrics as a live lyric video: words fly in as they're sung, linked by thin threads,
/// and repeated lines fill the screen as big tilted text.
struct LyricMotion: View {
    @EnvironmentObject private var spotify: SpotifyController
    @State private var stage: MotionStage?
    let lines: [LyricLine]
    let accent: Color

    init(lines: [LyricLine], accent: Color) {
        self.lines = lines
        self.accent = accent
    }

    var body: some View {
        GeometryReader { area in
            let shape = StageShape(area.size)
            let currentStage = stage

            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !spotify.isPlaying)) { timeline in
                // A word takes a moment to land, so it sets off very slightly early.
                let time = spotify.lyricsPosition(at: timeline.date) + 0.03
                Canvas { context, size in
                    currentStage?.draw(in: context, size: size, time: time, accent: accent)
                }
            }
            .task(id: shape) {
                // Laying out a whole song takes a moment, so do it in the background.
                let songLines = lines
                let made = await Task.detached(priority: .userInitiated) {
                    MotionStage(lines: songLines, shape: shape)
                }.value
                if !Task.isCancelled { stage = made }
            }
        }
        .accessibilityLabel("Lyrics")
        .accessibilityHint("Press S for lyrics as a list")
    }
}

// MARK: - The plan

private enum StageShape {
    case narrow
    case standard
    case wide // A shallow strip, like the space on the lock screen

    init(_ size: CGSize) {
        if size.width < 760 {
            self = .narrow
        } else if size.width > size.height * 2.4 {
            self = .wide
        } else {
            self = .standard
        }
    }

    /// The size that text is laid out for. The camera scales this to fit the real space.
    var width: Double { self == .narrow ? 860 : 1420 }
    var height: Double {
        switch self {
        case .narrow: return 700
        case .standard: return 760
        case .wide: return 540
        }
    }
}

/// A soft glow drawn once and reused, which is much lighter than blurring on every frame.
private struct Halo {
    let image: Image
    let frame: CGRect

    init?(around shape: Path) {
        let scale: CGFloat = 0.5
        let frame = shape.boundingRect.insetBy(dx: -44, dy: -44)
        let width = Int((frame.width * scale).rounded(.up))
        let height = Int((frame.height * scale).rounded(.up))
        guard width > 0, height > 0, width < 4000, let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        // The picture's y axis points up and the lyrics' y axis points down.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -frame.minX, y: -frame.minY)
        context.setShadow(offset: .zero, blur: 18, color: white)
        context.setFillColor(white)
        context.addPath(shape.cgPath)
        context.fillPath()

        guard let picture = context.makeImage() else { return nil }
        // As a template, it can be drawn in any colour later.
        image = Image(decorative: picture, scale: 1).renderingMode(.template)
        self.frame = frame
    }
}

private struct MotionWord {
    let shape: Path // Centred left to right, sitting on y = 0
    let width: Double
    let size: Double
    var x: Double
    var y: Double
    let start: TimeInterval
    let isKey: Bool
    let halo: Halo?

    var threadPoint: CGPoint {
        CGPoint(x: x - width / 2 - 8, y: y + size * 0.36 + 10)
    }
}

private struct MotionBlock {
    let isPoster: Bool
    let words: [MotionWord]
    let start: TimeInterval
    let end: TimeInterval
    let x: Double
    let y: Double
    let zoom: Double
    let tilt: Angle
}

/// Every line of the song laid out on one tall page. The camera moves down it as the song plays.
/// Each frame depends only on the time, so pausing and jumping around always look right.
private struct MotionStage {
    private let blocks: [MotionBlock]
    private let shape: StageShape

    init(lines: [LyricLine], shape: StageShape) {
        self.shape = shape
        let isNarrow = shape == .narrow

        var timesSung: [String: Int] = [:]
        for line in lines { timesSung[line.text.lowercased(), default: 0] += 1 }

        var blocks: [MotionBlock] = []
        var bottom = 0.0
        var posterCount = 0

        for line in lines {
            let previousIsPoster = blocks.last?.isPoster ?? false
            let isRepeated = (timesSung[line.text.lowercased()] ?? 0) > 1
            let isPoster = (isRepeated || line.id % 4 == 3)
                && (2...9).contains(line.words.count)
                && !previousIsPoster

            var words = isPoster
                ? Self.posterLayout(line.words, maxWidth: isNarrow ? 760 : 1250)
                : Self.threadLayout(line.words, maxWidth: isNarrow ? 640 : 1000, seed: line.id)

            // Work out how big the block is, then centre it below the previous one.
            var left = Double.infinity, right = -Double.infinity
            var top = Double.infinity, base = -Double.infinity
            for word in words {
                left = min(left, word.x - word.width / 2)
                right = max(right, word.x + word.width / 2)
                top = min(top, word.y - word.size * 0.4)
                base = max(base, word.y + word.size * 0.4)
            }
            guard !words.isEmpty else { continue }

            let height = base - top
            let gap: Double = blocks.isEmpty ? 0 : (isPoster || previousIsPoster ? 230 : 120)
            let sway: Double = (isNarrow || isPoster) ? 0 : (line.id % 2 == 0 ? -70 : 70)
            let centreY = bottom + gap + height / 2
            let shiftX = sway - (left + right) / 2
            let shiftY = centreY - (top + base) / 2
            for index in words.indices {
                words[index].x += shiftX
                words[index].y += shiftY
            }
            bottom = centreY + height / 2

            var tilt = Angle.zero
            if isPoster {
                tilt = .degrees(posterCount % 2 == 0 ? -3.5 : 3)
                posterCount += 1
            }

            blocks.append(MotionBlock(
                isPoster: isPoster,
                words: words,
                start: line.time,
                end: line.end,
                x: sway,
                y: centreY,
                zoom: min(1, shape.height * 0.8 / height),
                tilt: tilt
            ))
        }
        self.blocks = blocks
    }

    /// Two to four rows of big text, with the last row in the accent colour.
    private static func posterLayout(_ words: [LyricWord], maxWidth: Double) -> [MotionWord] {
        let size = 150.0
        let space = size * 0.26
        let shapes = words.map { glyphs(for: $0.text, size: size) }
        let total = shapes.map { $0.width }.reduce(0, +) + space * Double(words.count - 1)
        let fewestRows = words.count >= 4 ? 2 : 1
        let rowCount = min(4, max(fewestRows, Int((total / maxWidth).rounded(.up))))
        let target = total / Double(rowCount)

        var rows: [[Int]] = [[]]
        var x = 0.0
        for index in words.indices {
            let width = shapes[index].width
            if !rows[rows.count - 1].isEmpty, x + width / 2 > target, rows.count < rowCount {
                rows.append([])
                x = 0
            }
            rows[rows.count - 1].append(index)
            x += width + space
        }

        let rowWidths = rows.map { row -> Double in
            let widths = row.map { shapes[$0].width }
            return widths.reduce(0, +) + space * Double(row.count - 1)
        }
        let fit = min(1, maxWidth / max(1, rowWidths.max() ?? 1))
        let shrink = CGAffineTransform(scaleX: fit, y: fit)

        var result: [MotionWord] = []
        for (rowIndex, row) in rows.enumerated() {
            var x = -rowWidths[rowIndex] / 2
            for index in row {
                let width = shapes[index].width
                let shape = shapes[index].path.applying(shrink)
                let isKey = rows.count > 1 && rowIndex == rows.count - 1
                result.append(MotionWord(
                    shape: shape,
                    width: width * fit,
                    size: size * fit,
                    x: (x + width / 2) * fit,
                    y: Double(rowIndex) * size * fit * 1.02,
                    start: words[index].start,
                    isKey: isKey,
                    halo: isKey ? Halo(around: shape) : nil
                ))
                x += width + space
            }
        }
        return result
    }

    /// Scattered words: the longest is big and coloured, and short ones hang underneath.
    private static func threadLayout(_ words: [LyricWord], maxWidth: Double, seed: Int) -> [MotionWord] {
        var random = SeededRandom(seed: seed)
        let lengths = words.map { word in word.text.filter { $0.isLetter || $0.isNumber }.count }
        let longest = lengths.max() ?? 0
        let keyIndex = lengths.lastIndex(of: longest)

        var result: [MotionWord] = []
        var x = 0.0, y = 0.0
        var smallEdge = -Double.infinity

        for (index, word) in words.enumerated() {
            let isKey = index == keyIndex
            let isSmall = !isKey && lengths[index] <= 3 && words.count > 2
            var size: Double = isSmall ? 46 : (isKey ? 108 : 78)
            var glyph = glyphs(for: word.text, size: size)
            if glyph.width > maxWidth {
                let fit = maxWidth / glyph.width
                glyph.path = glyph.path.applying(CGAffineTransform(scaleX: fit, y: fit))
                glyph.width = maxWidth
                size *= fit
            }

            if x > 0, x + glyph.width > maxWidth {
                x = min(40 + random.next() * 120, maxWidth - glyph.width)
                y += 162
                smallEdge = -Double.infinity
            }

            let wordX: Double
            let wordY: Double
            if isSmall {
                let left = max(x - 8, smallEdge + 18)
                wordX = left + glyph.width / 2
                wordY = y + 80
                smallEdge = left + glyph.width
                x = max(x, left + glyph.width * 0.55)
            } else {
                wordX = x + glyph.width / 2
                wordY = y + (random.next() - 0.5) * 20
                x += glyph.width + 28
            }

            result.append(MotionWord(
                shape: glyph.path,
                width: glyph.width,
                size: size,
                x: wordX,
                y: wordY,
                start: word.start,
                isKey: isKey,
                halo: isKey ? Halo(around: glyph.path) : nil
            ))
        }
        return result
    }

    /// Turns a word into an outline, which stays sharp at any size.
    private static func glyphs(for text: String, size: Double) -> (path: Path, width: Double) {
        let font = NSFont.systemFont(ofSize: size, weight: .heavy)
        let string = NSAttributedString(string: text.uppercased(), attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(string)
        let width = Double(CTLineGetTypographicBounds(line, nil, nil, nil))
        let outline = CGMutablePath()

        // A word can use several fonts, for example when it isn't in the Latin alphabet.
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let runFont = attributes[kCTFontAttributeName as String] as? NSFont else { continue }

            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)

            for index in 0..<count {
                guard let glyph = CTFontCreatePathForGlyph(runFont as CTFont, glyphs[index], nil) else { continue }
                // Font outlines point up, but the screen's y axis points down.
                let placed = CGAffineTransform(
                    a: 1, b: 0, c: 0, d: -1,
                    tx: positions[index].x - CGFloat(width / 2),
                    ty: -positions[index].y
                )
                outline.addPath(glyph, transform: placed)
            }
        }
        return (Path(outline), width)
    }

    // MARK: - Drawing

    func draw(in canvas: GraphicsContext, size: CGSize, time: TimeInterval, accent: Color) {
        guard !blocks.isEmpty else { return }
        let current = blocks.lastIndex { time >= $0.start - 0.25 } ?? 0
        let block = blocks[current]
        let previous = current > 0 ? blocks[current - 1] : nil

        // Move the camera from the previous line to this one.
        let nextStart = current + 1 < blocks.count ? blocks[current + 1].start : block.end
        let length = max(0.1, nextStart - block.start)
        let arrival = easeInOut(clamp((time - block.start + 0.25) / min(0.7, length)))
        let cameraX = mix(previous?.x ?? block.x, block.x, arrival) - sin(time * 0.5) * 8
        let cameraY = mix(previous?.y ?? block.y, block.y, arrival) - cos(time * 0.4) * 6
        let blockZoom = mix(previous?.zoom ?? block.zoom, block.zoom, arrival)
        let widthFit = Double(size.width) / shape.width
        let heightFit = Double(size.height) / shape.height
        let slowPush = 1 + 0.04 * clamp((time - block.start) / max(1, length))
        let zoom = min(widthFit, heightFit) * blockZoom * slowPush

        var camera = canvas
        camera.translateBy(x: size.width / 2, y: size.height / 2)
        camera.scaleBy(x: CGFloat(zoom), y: CGFloat(zoom))
        camera.translateBy(x: CGFloat(-cameraX), y: CGFloat(-cameraY))

        for index in max(0, current - 2)...current {
            var opacity = 1.0
            if index < current {
                // Earlier lines dim, then disappear.
                let dimmed = block.isPoster ? 0.12 : 0.42
                opacity = index == current - 1 ? mix(1, dimmed, arrival) : dimmed * (1 - arrival)
            }
            guard opacity > 0.01 else { continue }

            var layer = camera
            layer.opacity = opacity
            if blocks[index].isPoster {
                drawPoster(blocks[index], in: layer, time: time, accent: accent, glows: index == current)
            } else {
                let before = index > 0 && !blocks[index - 1].isPoster ? blocks[index - 1].words.last : nil
                drawThreads(blocks[index], after: before, in: layer, time: time, accent: accent)
                drawScattered(blocks[index], in: layer, time: time, accent: accent, glows: index == current)
            }
        }
    }

    private func drawThreads(
        _ block: MotionBlock,
        after lastWord: MotionWord?,
        in layer: GraphicsContext,
        time: TimeInterval,
        accent: Color
    ) {
        var previous = lastWord
        for word in block.words {
            defer { previous = word }
            guard let from = previous?.threadPoint else { continue }
            let progress = easeOut(clamp((time - word.start + 0.25) / 0.45))
            guard progress > 0 else { continue }

            let to = word.threadPoint
            let dx = to.x - from.x
            let dy = to.y - from.y
            let sag = min(70, 30 + abs(dx) * 0.12)

            var thread = Path()
            thread.move(to: from)
            thread.addCurve(
                to: to,
                control1: CGPoint(x: from.x + dx * 0.3, y: from.y + sag + dy * 0.1),
                control2: CGPoint(x: to.x - dx * 0.3, y: to.y + sag - dy * 0.35)
            )

            let colour = word.isKey ? accent : Color.white
            layer.stroke(
                thread.trimmedPath(from: 0, to: CGFloat(progress)),
                with: .color(colour.opacity(0.5)),
                lineWidth: 1.8
            )
            if progress > 0.9 {
                let dot = CGRect(x: to.x - 3.5, y: to.y - 3.5, width: 7, height: 7)
                layer.fill(Path(ellipseIn: dot), with: .color(colour.opacity(0.8)))
            }
        }
    }

    private func drawScattered(
        _ block: MotionBlock,
        in layer: GraphicsContext,
        time: TimeInterval,
        accent: Color,
        glows: Bool
    ) {
        for word in block.words {
            let progress = clamp((time - word.start + 0.1) / 0.28)
            guard progress > 0 else { continue }

            var pen = layer
            let rise = (1 - easeOut(progress)) * 34
            let scale = 0.62 + 0.38 * overshoot(progress)
            pen.opacity *= clamp(progress * 2)
            pen.translateBy(x: CGFloat(word.x), y: CGFloat(word.y + rise))
            pen.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            fill(word, with: word.isKey ? accent : .white, glow: glows && word.isKey, in: pen)
        }
    }

    private func drawPoster(
        _ block: MotionBlock,
        in layer: GraphicsContext,
        time: TimeInterval,
        accent: Color,
        glows: Bool
    ) {
        var tilted = layer
        tilted.translateBy(x: CGFloat(block.x), y: CGFloat(block.y))
        tilted.rotate(by: block.tilt)
        tilted.translateBy(x: CGFloat(-block.x), y: CGFloat(-block.y))

        for (index, word) in block.words.enumerated() {
            let entrance = easeOut(clamp((time - block.start + 0.3 - Double(index) * 0.03) / 0.4))
            guard entrance > 0 else { continue }
            let sung = easeOut(clamp((time - word.start + 0.05) / 0.18))
            let pop = 1 + 0.05 * sin(Double.pi * clamp((time - word.start) / 0.35))

            var pen = tilted
            pen.opacity *= entrance
            pen.translateBy(x: CGFloat(word.x), y: CGFloat(word.y + (1 - entrance) * 70))
            pen.scaleBy(x: CGFloat(pop), y: CGFloat(pop))

            if sung < 1 {
                var waiting = pen
                waiting.opacity *= 0.32 * (1 - sung)
                fill(word, with: .white, glow: false, in: waiting)
            }
            if sung > 0 {
                var lit = pen
                lit.opacity *= sung
                fill(word, with: word.isKey ? accent : .white, glow: glows && word.isKey, in: lit)
            }
        }
    }

    private func fill(_ word: MotionWord, with colour: Color, glow: Bool, in context: GraphicsContext) {
        var pen = context
        pen.translateBy(x: 0, y: CGFloat(word.size * 0.36))
        if glow, let halo = word.halo {
            var light = pen.resolve(halo.image)
            light.shading = .color(colour.opacity(0.75))
            pen.draw(light, in: halo.frame)
        }
        pen.fill(word.shape, with: .color(colour))
    }
}

// MARK: - Maths

private func clamp(_ value: Double) -> Double { min(1, max(0, value)) }

private func mix(_ from: Double, _ to: Double, _ amount: Double) -> Double {
    from + (to - from) * amount
}

private func easeOut(_ x: Double) -> Double { 1 - pow(1 - x, 3) }

private func easeInOut(_ x: Double) -> Double {
    x < 0.5 ? 4 * x * x * x : 1 - pow(2 - 2 * x, 3) / 2
}

/// Goes slightly past the end and settles back.
private func overshoot(_ x: Double) -> Double {
    1 + 2.2 * pow(x - 1, 3) + 1.2 * pow(x - 1, 2)
}

/// Gives the same "random" layout every time a song is played.
private struct SeededRandom {
    private var state: UInt32

    init(seed: Int) {
        state = UInt32(truncatingIfNeeded: seed) &* 2_654_435_761 &+ 1_013_904_223
    }

    /// A number from 0 up to 1.
    mutating func next() -> Double {
        state = state &* 1_664_525 &+ 1_013_904_223
        return Double(state) / 4_294_967_296
    }
}
