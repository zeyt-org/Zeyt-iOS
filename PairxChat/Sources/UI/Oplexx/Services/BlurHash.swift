// Adapted from Oplexx Services/BlurHash.swift
import UIKit

/// BlurHash encoder/decoder — compact image placeholder representation.
/// Pure Swift implementation (no C++ dependency).
/// Based on https://github.com/woltapp/blurhash (MIT License).
enum BlurHash {

    // MARK: - Decode (server → client placeholder)

    static func decode(_ blurHash: String, width: Int = 32, height: Int = 32, punch: Float = 1) -> UIImage? {
        guard width > 0, height > 0, punch.isFinite, punch >= 0 else { return nil }
        guard blurHash.count >= 6 else { return nil }

        let sizeFlag = base83Decode(String(blurHash[blurHash.startIndex ..< blurHash.index(blurHash.startIndex, offsetBy: 1)]))
        let numY = (sizeFlag / 9) + 1
        let numX = (sizeFlag % 9) + 1

        let expected = 4 + 2 * numX * numY
        guard blurHash.count == expected else { return nil }

        let quantisedMaximumValue = base83Decode(String(blurHash[blurHash.index(blurHash.startIndex, offsetBy: 1) ..< blurHash.index(blurHash.startIndex, offsetBy: 2)]))
        let maximumValue = Float(quantisedMaximumValue + 1) / 166

        var colors = [(Float, Float, Float)]()
        for i in 0 ..< numX * numY {
            if i == 0 {
                let value = base83Decode(String(blurHash[blurHash.index(blurHash.startIndex, offsetBy: 2) ..< blurHash.index(blurHash.startIndex, offsetBy: 6)]))
                colors.append(decodeDC(value))
            } else {
                let startIdx = blurHash.index(blurHash.startIndex, offsetBy: 4 + i * 2)
                let endIdx = blurHash.index(startIdx, offsetBy: 2)
                let value = base83Decode(String(blurHash[startIdx ..< endIdx]))
                colors.append(decodeAC(value, maximumValue: maximumValue * punch))
            }
        }

        // Pure Swift decode — replaces BlurHashBridge.decodeRGBA
        let cosX = buildCosineTable(basisCount: numX, sampleCount: width)
        let cosY = buildCosineTable(basisCount: numY, sampleCount: height)

        var pixels = [UInt8](repeating: 0, count: width * height * 4)

        for y in 0 ..< height {
            for x in 0 ..< width {
                var r: Float = 0, g: Float = 0, b: Float = 0

                for j in 0 ..< numY {
                    let basisY = cosY[j * height + y]
                    for i in 0 ..< numX {
                        let basis = cosX[i * width + x] * basisY
                        let color = colors[j * numX + i]
                        r += color.0 * basis
                        g += color.1 * basis
                        b += color.2 * basis
                    }
                }

                let idx = (y * width + x) * 4
                pixels[idx]     = linearToSRGBByte(r)
                pixels[idx + 1] = linearToSRGBByte(g)
                pixels[idx + 2] = linearToSRGBByte(b)
                pixels[idx + 3] = 255
            }
        }

        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData),
              let cgImage = CGImage(
                width: width, height: height,
                bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil, shouldInterpolate: true,
                intent: .defaultIntent
              ) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    // MARK: - Encode (client-side on upload)

    static func encode(_ image: UIImage, numberOfComponents components: (Int, Int) = (4, 3)) -> String? {
        let width = 32, height = 32
        let (numX, numY) = components
        guard (1 ... 9).contains(numX), (1 ... 9).contains(numY) else { return nil }
        guard let cgImage = image.cgImage else { return nil }

        let rgba = resizeForEncoding(cgImage, width: width, height: height)
        guard rgba.count == width * height * 4 else { return nil }

        // Pure Swift encode — replaces BlurHashBridge.encodeFactors
        let cosX = buildCosineTable(basisCount: numX, sampleCount: width)
        let cosY = buildCosineTable(basisCount: numY, sampleCount: height)

        // Convert sRGB → linear
        let pixelCount = width * height
        var linear = [Float](repeating: 0, count: pixelCount * 3)
        for p in 0 ..< pixelCount {
            linear[p * 3]     = sRGBToLinear(Float(rgba[p * 4])     / 255)
            linear[p * 3 + 1] = sRGBToLinear(Float(rgba[p * 4 + 1]) / 255)
            linear[p * 3 + 2] = sRGBToLinear(Float(rgba[p * 4 + 2]) / 255)
        }

        var factors = [(Float, Float, Float)]()
        for j in 0 ..< numY {
            for i in 0 ..< numX {
                var r: Float = 0, g: Float = 0, b: Float = 0
                for y in 0 ..< height {
                    let basisY = cosY[j * height + y]
                    for x in 0 ..< width {
                        let basis = cosX[i * width + x] * basisY
                        let idx = (y * width + x) * 3
                        r += basis * linear[idx]
                        g += basis * linear[idx + 1]
                        b += basis * linear[idx + 2]
                    }
                }
                let scale: Float = (i == 0 && j == 0) ? 1.0 : 2.0
                let norm = scale / Float(pixelCount)
                factors.append((r * norm, g * norm, b * norm))
            }
        }

        let dc = factors[0]
        let acValues = factors.dropFirst()

        var result = ""
        let sizeFlag = (numX - 1) + (numY - 1) * 9
        result += base83Encode(sizeFlag, length: 1)

        var maxVal: Float = 0
        for ac in acValues {
            maxVal = max(maxVal, abs(ac.0), abs(ac.1), abs(ac.2))
        }

        let quantisedMax: Int
        if acValues.isEmpty {
            quantisedMax = 0
            result += base83Encode(0, length: 1)
        } else {
            quantisedMax = max(0, min(82, Int(floor(maxVal * 166 - 0.5))))
            result += base83Encode(quantisedMax, length: 1)
        }

        result += base83Encode(encodeDC(dc), length: 4)

        let realMax = Float(quantisedMax + 1) / 166
        for ac in acValues {
            result += base83Encode(encodeAC(ac, maximumValue: realMax), length: 2)
        }

        return result
    }

    // MARK: - Cosine Table

    private static func buildCosineTable(basisCount: Int, sampleCount: Int) -> [Float] {
        var table = [Float](repeating: 0, count: basisCount * sampleCount)
        for basis in 0 ..< basisCount {
            for sample in 0 ..< sampleCount {
                table[basis * sampleCount + sample] = cos(.pi * Float(basis * sample) / Float(sampleCount))
            }
        }
        return table
    }

    // MARK: - Base83

    private static let base83Chars = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz#$%*+,-.:;=?@[]^_{|}~")

    private static func base83Decode(_ str: String) -> Int {
        var value = 0
        for char in str {
            if let idx = base83Chars.firstIndex(of: char) { value = value * 83 + idx }
        }
        return value
    }

    private static func base83Encode(_ value: Int, length: Int) -> String {
        var result = [Character]()
        for i in 1 ... length {
            let digit = (value / pow83(length - i)) % 83
            result.append(base83Chars[digit])
        }
        return String(result)
    }

    private static func pow83(_ exp: Int) -> Int {
        var r = 1; for _ in 0 ..< exp { r *= 83 }; return r
    }

    // MARK: - Color

    private static func sRGBToLinear(_ value: Float) -> Float {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    private static func linearToSRGB(_ value: Float) -> Float {
        let v = max(0, min(1, value))
        return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
    }

    private static func linearToSRGBByte(_ value: Float) -> UInt8 {
        UInt8(max(0, min(255, Int(linearToSRGB(value) * 255 + 0.5))))
    }

    private static func decodeDC(_ value: Int) -> (Float, Float, Float) {
        (sRGBToLinear(Float(value >> 16) / 255),
         sRGBToLinear(Float((value >> 8) & 255) / 255),
         sRGBToLinear(Float(value & 255) / 255))
    }

    private static func decodeAC(_ value: Int, maximumValue: Float) -> (Float, Float, Float) {
        let qR = value / (19 * 19), qG = (value / 19) % 19, qB = value % 19
        return (signPow((Float(qR) - 9) / 9, 2) * maximumValue,
                signPow((Float(qG) - 9) / 9, 2) * maximumValue,
                signPow((Float(qB) - 9) / 9, 2) * maximumValue)
    }

    private static func encodeDC(_ value: (Float, Float, Float)) -> Int {
        let r = Int(max(0, min(255, linearToSRGB(value.0) * 255 + 0.5)))
        let g = Int(max(0, min(255, linearToSRGB(value.1) * 255 + 0.5)))
        let b = Int(max(0, min(255, linearToSRGB(value.2) * 255 + 0.5)))
        return (r << 16) + (g << 8) + b
    }

    private static func encodeAC(_ value: (Float, Float, Float), maximumValue: Float) -> Int {
        func q(_ val: Float) -> Int { max(0, min(18, Int(floor(signPow(val / maximumValue, 0.5) * 9 + 9.5)))) }
        return q(value.0) * 19 * 19 + q(value.1) * 19 + q(value.2)
    }

    private static func signPow(_ value: Float, _ exp: Float) -> Float {
        copysign(pow(abs(value), exp), value)
    }

    private static func resizeForEncoding(_ source: CGImage, width: Int, height: Int) -> [UInt8] {
        guard width > 0, height > 0 else { return [] }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let ctx = CGContext(
            data: &pixels, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return [] }
        ctx.interpolationQuality = .low
        ctx.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixels
    }
}
