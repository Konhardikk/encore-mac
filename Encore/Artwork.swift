import CoreImage
import ImageIO
import SwiftUI

/// An album cover, plus everything the screen needs that's worked out from it.
struct Artwork {
    let url: URL
    let cover: CGImage
    /// A small, blurred copy that is stretched to fill the window.
    /// Blurring once here is much lighter than blurring the full window on every frame.
    let backdrop: CGImage
    /// The cover's strongest colour, lightened so it shows up on a dark background.
    let accent: Color
    /// 0 is black, 1 is white.
    let brightness: Double

    private static let imageContext = CIContext()

    static func load(from url: URL) async -> Artwork? {
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cover = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }

        let colours = analyse(cover)
        return Artwork(
            url: url,
            cover: cover,
            backdrop: blurred(cover) ?? cover,
            accent: colours.accent,
            brightness: colours.brightness
        )
    }

    private static func blurred(_ image: CGImage) -> CGImage? {
        let input = CIImage(cgImage: image)
        let scale = 200 / max(input.extent.width, input.extent.height)
        let small = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let output = small.clampedToExtent().applyingGaussianBlur(sigma: 14)
        return imageContext.createCGImage(output, from: small.extent.integral)
    }

    private static func analyse(_ image: CGImage) -> (accent: Color, brightness: Double) {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            context?.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }

        var red = 0.0, green = 0.0, blue = 0.0
        var totalWeight = 0.0, totalBrightness = 0.0

        for index in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[index]) / 255
            let g = Double(pixels[index + 1]) / 255
            let b = Double(pixels[index + 2]) / 255
            totalBrightness += luminance(r, g, b)

            // Vivid pixels count for more, so one bright detail can set the colour.
            let highest = max(r, g, b)
            let saturation = highest > 0 ? (highest - min(r, g, b)) / highest : 0
            let weight = saturation * saturation * highest
            red += r * weight
            green += g * weight
            blue += b * weight
            totalWeight += weight
        }

        let brightness = totalBrightness / Double(side * side)
        // Black and white covers have no real colour to pick.
        guard totalWeight > 5 else { return (.white, brightness) }

        red /= totalWeight
        green /= totalWeight
        blue /= totalWeight

        let target = 0.65
        let current = luminance(red, green, blue)
        if current < target {
            let lift = (target - current) / (1 - current)
            red += (1 - red) * lift
            green += (1 - green) * lift
            blue += (1 - blue) * lift
        }
        return (Color(red: red, green: green, blue: blue), brightness)
    }

    private static func luminance(_ r: Double, _ g: Double, _ b: Double) -> Double {
        0.2126 * r + 0.7152 * g + 0.0722 * b
    }
}
