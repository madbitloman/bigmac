import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

let W = 1920
let H = 1080
let outDir = URL(fileURLWithPath: "promo/assets/plates", isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func makeContext() -> CGContext {
    let cs = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setShouldAntialias(true)
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldSmoothFonts(true)
    return ctx
}

func savePNG(_ ctx: CGContext, name: String) {
    let img = ctx.makeImage()!
    let url = outDir.appendingPathComponent(name)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
}

func drawText(
    _ ctx: CGContext,
    _ text: String,
    x: CGFloat,
    yTop: CGFloat,
    fontName: String,
    size: CGFloat,
    r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat = 1.0,
    tracking: CGFloat = 0,
    centered: Bool = false
) {
    let font = CTFontCreateWithName(fontName as CFString, size, nil)
    let color = CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r, g, b, a])!
    let attrs: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        NSAttributedString.Key(kCTKernAttributeName as String): tracking
    ]
    let attr = NSAttributedString(string: text, attributes: attrs)
    let line = CTLineCreateWithAttributedString(attr)
    let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    let drawX = centered ? x - bounds.width / 2.0 - bounds.origin.x : x
    let drawY = CGFloat(H) - yTop - size * 0.8
    ctx.saveGState()
    ctx.textMatrix = .identity
    ctx.textPosition = CGPoint(x: drawX, y: drawY)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

func fillRoundedRect(
    _ ctx: CGContext,
    x: CGFloat, yTop: CGFloat, w: CGFloat, h: CGFloat, radius: CGFloat,
    fill: [CGFloat], stroke: [CGFloat]? = nil, lineWidth: CGFloat = 1.5
) {
    let rect = CGRect(x: x, y: CGFloat(H) - yTop - h, width: w, height: h)
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.addPath(path)
    ctx.setFillColor(CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: fill)!)
    ctx.fillPath()
    if let st = stroke {
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: st)!)
        ctx.setLineWidth(lineWidth)
        ctx.strokePath()
    }
    ctx.restoreGState()
}

func drawReticle(_ ctx: CGContext, cx: CGFloat, cyTop: CGFloat, radius: CGFloat, color: [CGFloat]) {
    let cy = CGFloat(H) - cyTop
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: color)!)
    ctx.setLineWidth(1.5)
    ctx.strokeEllipse(in: CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2))
    let tick: CGFloat = 18
    for dx in [-1.0, 1.0] {
        ctx.move(to: CGPoint(x: cx + CGFloat(dx) * (radius - 6), y: cy))
        ctx.addLine(to: CGPoint(x: cx + CGFloat(dx) * (radius + tick), y: cy))
    }
    for dy in [-1.0, 1.0] {
        ctx.move(to: CGPoint(x: cx, y: cy + CGFloat(dy) * (radius - 6)))
        ctx.addLine(to: CGPoint(x: cx, y: cy + CGFloat(dy) * (radius + tick)))
    }
    ctx.strokePath()
    ctx.restoreGState()
}

// 1. Obsidian studio backdrop with subtle crimson radial aura & precision micro-grid
do {
    let ctx = makeContext()
    ctx.setFillColor(CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [0.027, 0.035, 0.031, 1.0])!)
    ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))

    // Radial crimson studio aura
    let cs = CGColorSpaceCreateDeviceRGB()
    let colors = [
        CGColor(colorSpace: cs, components: [0.34, 0.03, 0.06, 0.55])!,
        CGColor(colorSpace: cs, components: [0.12, 0.015, 0.025, 0.25])!,
        CGColor(colorSpace: cs, components: [0.027, 0.035, 0.031, 0.0])!
    ] as CFArray
    let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0.0, 0.48, 1.0])!
    ctx.drawRadialGradient(
        grad,
        startCenter: CGPoint(x: 960, y: 560), startRadius: 20,
        endCenter: CGPoint(x: 960, y: 560), endRadius: 820,
        options: []
    )

    // Subtle precision telemetry grid
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, 0.032])!)
    ctx.setLineWidth(1.0)
    for x in stride(from: 0, through: W, by: 80) {
        ctx.move(to: CGPoint(x: x, y: 0))
        ctx.addLine(to: CGPoint(x: x, y: H))
    }
    for y in stride(from: 0, through: H, by: 80) {
        ctx.move(to: CGPoint(x: 0, y: y))
        ctx.addLine(to: CGPoint(x: W, y: y))
    }
    ctx.strokePath()
    savePNG(ctx, name: "bg_obsidian.png")
}

// 2. Beat 1 HUD Overlay (Hero Blood Burger reveal)
do {
    let ctx = makeContext()
    // Subtle corner brackets
    let cs = CGColorSpaceCreateDeviceRGB()
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [0.93, 0.28, 0.34, 0.55])!)
    ctx.setLineWidth(2.0)
    let m: CGFloat = 56
    let b: CGFloat = 34
    // Top-left, top-right, bottom-left, bottom-right brackets
    let corners: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
        (m, CGFloat(H) - m, 1, -1),
        (CGFloat(W) - m, CGFloat(H) - m, -1, -1),
        (m, m, 1, 1),
        (CGFloat(W) - m, m, -1, 1)
    ]
    for (cx, cy, sx, sy) in corners {
        ctx.move(to: CGPoint(x: cx, y: cy + sy * b))
        ctx.addLine(to: CGPoint(x: cx, y: cy))
        ctx.addLine(to: CGPoint(x: cx + sx * b, y: cy))
    }
    ctx.strokePath()

    drawReticle(ctx, cx: 960, cyTop: 460, radius: 375, color: [0.93, 0.28, 0.34, 0.24])

    // Top telemetry strip
    drawText(ctx, "SYS.GUARD // MACOS LOCAL KERNEL", x: 90, yTop: 68, fontName: "Menlo-Bold", size: 17, r: 0.93, g: 0.33, b: 0.38, a: 0.9, tracking: 3.0)
    drawText(ctx, "BLOOD 0.0.19 · ZERO TELEMETRY", x: 1475, yTop: 68, fontName: "Menlo-Regular", size: 16, r: 0.65, g: 0.70, b: 0.74, a: 0.85, tracking: 2.0)

    // Bottom hero title
    fillRoundedRect(ctx, x: 560, yTop: 816, w: 800, h: 164, radius: 18, fill: [0.04, 0.05, 0.06, 0.72], stroke: [0.93, 0.28, 0.34, 0.42], lineWidth: 1.5)
    drawText(ctx, "BIGMAC", x: 960, yTop: 840, fontName: "HelveticaNeue-Bold", size: 76, r: 0.96, g: 0.97, b: 0.98, a: 1.0, tracking: 14.0, centered: true)
    drawText(ctx, "WRITTEN IN BLOOD  ·  MACOS CLEANER & DEFENDER", x: 960, yTop: 932, fontName: "Menlo-Bold", size: 19, r: 0.93, g: 0.33, b: 0.38, a: 0.96, tracking: 3.2, centered: true)
    savePNG(ctx, name: "overlay_beat1.png")
}

// 3. Beat 2 HUD Overlay (Malware Kill & Dev Junk Purge)
do {
    let ctx = makeContext()
    // Top-left live purge badge
    fillRoundedRect(ctx, x: 72, yTop: 64, w: 612, h: 108, radius: 14, fill: [0.05, 0.06, 0.07, 0.80], stroke: [0.93, 0.28, 0.34, 0.60], lineWidth: 1.6)
    drawText(ctx, "● ACTIVE PURGE // THREAT + DEV JUNK", x: 98, yTop: 82, fontName: "Menlo-Bold", size: 16, r: 0.95, g: 0.34, b: 0.40, a: 1.0, tracking: 2.2)
    drawText(ctx, "KILL MALWARE. VAPORIZE JUNK.", x: 98, yTop: 116, fontName: "HelveticaNeue-Bold", size: 30, r: 0.96, g: 0.97, b: 0.98, a: 1.0, tracking: 1.0)

    // Bottom pill telemetry strip
    let pills: [(String, String, [CGFloat])] = [
        ("XCODE & SIMULATORS", "92.5 GB SCANNED", [0.93, 0.33, 0.38, 1.0]),
        ("DOCKER & WORKTREES", "SAFE REVALIDATION", [0.89, 0.68, 0.34, 1.0]),
        ("BROWSER EXTENSIONS", "SQLITE DRIFT AUDIT", [0.93, 0.33, 0.38, 1.0]),
        ("ROOT APPS & MALWARE", "NEUTRALIZED", [0.35, 0.80, 0.56, 1.0])
    ]
    var px: CGFloat = 72
    for (title, sub, accent) in pills {
        fillRoundedRect(ctx, x: px, yTop: 936, w: 424, h: 86, radius: 12, fill: [0.05, 0.06, 0.07, 0.84], stroke: [accent[0], accent[1], accent[2], 0.55], lineWidth: 1.5)
        drawText(ctx, title, x: px + 22, yTop: 954, fontName: "Menlo-Bold", size: 15, r: accent[0], g: accent[1], b: accent[2], a: 1.0, tracking: 1.8)
        drawText(ctx, sub, x: px + 22, yTop: 984, fontName: "HelveticaNeue-Bold", size: 22, r: 0.94, g: 0.95, b: 0.97, a: 1.0, tracking: 0.6)
        px += 448
    }
    savePNG(ctx, name: "overlay_beat2.png")
}

// 4. Beat 3 End Card Overlay (Sterile Emerald Verified + Brand Lockup)
do {
    let ctx = makeContext()
    // Subtle dark vignette card on the right half so the Blood Burger sits hero-left
    fillRoundedRect(ctx, x: 860, yTop: 290, w: 960, h: 500, radius: 22, fill: [0.05, 0.06, 0.07, 0.82], stroke: [0.35, 0.80, 0.56, 0.45], lineWidth: 1.8)

    fillRoundedRect(ctx, x: 916, yTop: 344, w: 360, h: 40, radius: 20, fill: [0.10, 0.24, 0.17, 0.88], stroke: [0.35, 0.80, 0.56, 0.75], lineWidth: 1.2)
    drawText(ctx, "✓  MAC STERILE · 0 THREATS", x: 942, yTop: 356, fontName: "Menlo-Bold", size: 16, r: 0.42, g: 0.88, b: 0.64, a: 1.0, tracking: 2.0)

    drawText(ctx, "BIGMAC", x: 916, yTop: 422, fontName: "HelveticaNeue-Bold", size: 92, r: 0.97, g: 0.98, b: 0.99, a: 1.0, tracking: 10.0)
    drawText(ctx, "Clean. Inspect. Defend.", x: 918, yTop: 538, fontName: "HelveticaNeue-Medium", size: 38, r: 0.93, g: 0.34, b: 0.40, a: 1.0, tracking: 1.2)

    drawText(ctx, "100% WRITTEN IN BLOOD · NATIVE METAL UI · BSQLITE HISTORY", x: 918, yTop: 626, fontName: "Menlo-Regular", size: 17, r: 0.72, g: 0.76, b: 0.80, a: 0.95, tracking: 1.5)
    drawText(ctx, "XCODE · DOCKER · GIT WORKTREES · EXTENSIONS · FIREWALL", x: 918, yTop: 664, fontName: "Menlo-Regular", size: 17, r: 0.55, g: 0.60, b: 0.65, a: 0.90, tracking: 1.5)

    fillRoundedRect(ctx, x: 918, yTop: 718, w: 300, h: 42, radius: 10, fill: [0.93, 0.28, 0.34, 0.92])
    drawText(ctx, "LOCAL FIRST · MACOS", x: 954, yTop: 731, fontName: "Menlo-Bold", size: 16, r: 1.0, g: 1.0, b: 1.0, a: 1.0, tracking: 2.2)

    savePNG(ctx, name: "overlay_beat3.png")
}

// 5. Synthesize 10-second cinematic 48kHz stereo WAV soundtrack
func writeWav(path: String, sampleRate: Int = 48000, seconds: Double = 10.0) throws {
    let totalSamples = Int(Double(sampleRate) * seconds)
    var left = [Double](repeating: 0.0, count: totalSamples)
    var right = [Double](repeating: 0.0, count: totalSamples)

    for i in 0..<totalSamples {
        let t = Double(i) / Double(sampleRate)
        var sL = 0.0
        var sR = 0.0

        // Deep obsidian sub drone (55 Hz + harmonic 110 Hz)
        let envAll = min(1.0, t / 0.25) * min(1.0, (seconds - t) / 0.6)
        let drone = sin(2.0 * .pi * 55.0 * t) * 0.20 + sin(2.0 * .pi * 110.5 * t) * 0.06
        sL += drone * envAll
        sR += drone * envAll

        // Beat 1 heartbeat pulse (0.3s, 1.3s, 2.3s)
        for hb in [0.35, 1.35, 2.35] {
            let dt = t - hb
            if dt >= 0 && dt < 0.45 {
                let env = exp(-dt * 11.0)
                let f = 92.0 * exp(-dt * 4.5) + 38.0
                let v = sin(2.0 * .pi * f * dt) * env * 0.42
                sL += v
                sR += v
            }
        }

        // Riser into Beat 2 (2.4s -> 3.2s)
        if t >= 2.35 && t < 3.20 {
            let u = (t - 2.35) / 0.85
            let f = 140.0 + u * u * 520.0
            let v = sin(2.0 * .pi * f * t) * u * u * 0.16
            sL += v * 0.9
            sR += v * 1.1
        }

        // Beat 2 massive crimson laser impact + plasma beam (3.20s -> 7.15s)
        if t >= 3.20 && t < 7.20 {
            let dt = t - 3.20
            // Sub boom
            if dt < 1.2 {
                let env = exp(-dt * 4.2)
                let f = 135.0 * exp(-dt * 6.0) + 34.0
                let boom = tanh(sin(2.0 * .pi * f * dt) * 2.2) * env * 0.55
                sL += boom
                sR += boom
            }
            // High-tech laser plasma hum
            let beamEnv = min(1.0, dt / 0.08) * max(0.0, 1.0 - max(0.0, dt - 3.4) / 0.5)
            let mod = 1.0 + 0.35 * sin(2.0 * .pi * 16.0 * dt)
            let beam = (sin(2.0 * .pi * 220.0 * t) * 0.09 + sin(2.0 * .pi * 443.0 * t) * 0.06 + sin(2.0 * .pi * 880.0 * t) * 0.03) * mod * beamEnv
            sL += beam * 0.92
            sR += beam * 1.08

            // Crisp digital purge ticks as junk/malware vaporize
            for pt in [3.75, 4.35, 4.95, 5.55, 6.15, 6.65] {
                let pdt = t - pt
                if pdt >= 0 && pdt < 0.22 {
                    let pEnv = exp(-pdt * 24.0)
                    let pf = 660.0 + (pt - 3.75) * 140.0
                    let tick = sin(2.0 * .pi * pf * pdt) * pEnv * 0.18
                    sL += tick * 0.85
                    sR += tick * 1.15
                }
            }
        }

        // Beat 3 sterile emerald chord + clean impact (7.20s -> 10.0s)
        if t >= 7.20 {
            let dt = t - 7.20
            let hitEnv = exp(-dt * 5.0)
            let hit = sin(2.0 * .pi * (88.0 * exp(-dt * 4.0) + 42.0) * dt) * hitEnv * 0.40
            let padEnv = min(1.0, dt / 0.12) * exp(-dt * 0.72)
            let c1 = sin(2.0 * .pi * 220.0 * dt) * 0.12
            let c2 = sin(2.0 * .pi * 329.63 * dt) * 0.09
            let c3 = sin(2.0 * .pi * 440.0 * dt) * 0.07
            let c4 = sin(2.0 * .pi * 659.25 * dt) * 0.045
            sL += hit + (c1 + c2 * 1.05 + c3 * 0.95 + c4) * padEnv
            sR += hit + (c1 + c2 * 0.95 + c3 * 1.05 + c4) * padEnv
        }

        left[i] = max(-0.95, min(0.95, tanh(sL * 1.15)))
        right[i] = max(-0.95, min(0.95, tanh(sR * 1.15)))
    }

    var data = Data()
    func appendU32(_ v: UInt32) {
        var le = v.littleEndian
        data.append(Data(bytes: &le, count: 4))
    }
    func appendU16(_ v: UInt16) {
        var le = v.littleEndian
        data.append(Data(bytes: &le, count: 2))
    }

    let dataSize = UInt32(totalSamples * 4)
    data.append("RIFF".data(using: .ascii)!)
    appendU32(36 + dataSize)
    data.append("WAVE".data(using: .ascii)!)
    data.append("fmt ".data(using: .ascii)!)
    appendU32(16)
    appendU16(1) // PCM
    appendU16(2) // stereo
    appendU32(UInt32(sampleRate))
    appendU32(UInt32(sampleRate * 4))
    appendU16(4)
    appendU16(16)
    data.append("data".data(using: .ascii)!)
    appendU32(dataSize)

    for i in 0..<totalSamples {
        var l16 = Int16(left[i] * 32760.0).littleEndian
        var r16 = Int16(right[i] * 32760.0).littleEndian
        data.append(Data(bytes: &l16, count: 2))
        data.append(Data(bytes: &r16, count: 2))
    }
    try data.write(to: URL(fileURLWithPath: path))
}

try writeWav(path: "promo/assets/blood_burger_audio.wav")

// 6. Spec-compliant uncompressed 16-bit half-float RGBA OpenEXR writer with square pixels & screenWindow metadata
func writeLinearEXR(fromPNGPath srcPath: String, toEXRPath dstPath: String, hdrCrimsonBoost: Float = 1.0) throws {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: srcPath) as CFURL, nil),
          let cgImg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        throw NSError(domain: "EXR", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cannot load \(srcPath)"])
    }
    let w = cgImg.width
    let h = cgImg.height
    let cs = CGColorSpaceCreateDeviceRGB()
    var rgba = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(
        data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.draw(cgImg, in: CGRect(x: 0, y: 0, width: w, height: h))

    var out = Data()
    out.reserveCapacity(w * h * 8 + 4096)

    func putU32(_ v: UInt32) { var le = v.littleEndian; out.append(Data(bytes: &le, count: 4)) }
    func putI32(_ v: Int32) { var le = v.littleEndian; out.append(Data(bytes: &le, count: 4)) }
    func putU64(_ v: UInt64) { var le = v.littleEndian; out.append(Data(bytes: &le, count: 8)) }
    func putF32(_ v: Float) { putU32(v.bitPattern) }
    func putCStr(_ s: String) { out.append(s.data(using: .ascii)!); out.append(0) }
    func putAttr(_ name: String, _ type: String, _ body: () -> Void) {
        putCStr(name)
        putCStr(type)
        let sizePos = out.count
        putI32(0)
        let start = out.count
        body()
        let len = Int32(out.count - start)
        var le = len.littleEndian
        out.replaceSubrange(sizePos..<(sizePos + 4), with: Data(bytes: &le, count: 4))
    }

    // Magic + Version 2 (single-part scanline)
    putU32(20000630)
    putU32(2)

    // channels (alphabetical order: A, B, G, R; pixelType = 1 = HALF)
    putAttr("channels", "chlist") {
        for ch in ["A", "B", "G", "R"] {
            putCStr(ch)
            putI32(1) // HALF
            out.append(0) // pLinear
            out.append(contentsOf: [0, 0, 0]) // reserved
            putI32(1) // xSampling
            putI32(1) // ySampling
        }
        out.append(0) // end of chlist
    }
    putAttr("compression", "compression") { out.append(0) } // NO_COMPRESSION
    putAttr("dataWindow", "box2i") { putI32(0); putI32(0); putI32(Int32(w - 1)); putI32(Int32(h - 1)) }
    putAttr("displayWindow", "box2i") { putI32(0); putI32(0); putI32(Int32(w - 1)); putI32(Int32(h - 1)) }
    putAttr("lineOrder", "lineOrder") { out.append(0) } // INCREASING_Y
    putAttr("pixelAspectRatio", "float") { putF32(1.0) }
    putAttr("screenWindowCenter", "v2f") { putF32(0.0); putF32(0.0) }
    putAttr("screenWindowWidth", "float") { putF32(1.0) }
    out.append(0) // end of header

    // Scanline offset table
    let tablePos = out.count
    for _ in 0..<h { putU64(0) }

    // sRGB -> linear LUT (0..255)
    var srgbToLin = [Float](repeating: 0, count: 256)
    for i in 0..<256 {
        let s = Float(i) / 255.0
        srgbToLin[i] = s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
    }

    let rowBytes = w * 4 * 2 // 4 half channels * 2 bytes
    var lineBuf = [UInt16](repeating: 0, count: w * 4)

    for y in 0..<h {
        let offset = UInt64(out.count)
        var offLE = offset.littleEndian
        out.replaceSubrange((tablePos + y * 8)..<(tablePos + y * 8 + 8), with: Data(bytes: &offLE, count: 8))

        putI32(Int32(y))
        putI32(Int32(rowBytes))

        let rowBase = y * w * 4
        for x in 0..<w {
            let p = rowBase + x * 4
            let a8 = rgba[p + 3]
            let a = Float(a8) / 255.0
            var r: Float = 0
            var g: Float = 0
            var b: Float = 0
            if a8 > 0 {
                // Unpremultiply sRGB -> linear -> premultiply for OpenEXR
                let invA = 255.0 / Float(a8)
                let sr = min(255, Int((Float(rgba[p]) * invA).rounded()))
                let sg = min(255, Int((Float(rgba[p + 1]) * invA).rounded()))
                let sb = min(255, Int((Float(rgba[p + 2]) * invA).rounded()))
                r = srgbToLin[sr] * a
                g = srgbToLin[sg] * a
                b = srgbToLin[sb] * a
                // Optional HDR molten crimson boost for optical_glow on laser/magma highlights
                if hdrCrimsonBoost > 1.0 && r > 0.55 && r > g * 1.45 {
                    let excess = (r - 0.55) / 0.45
                    let mult = 1.0 + excess * (hdrCrimsonBoost - 1.0)
                    r *= mult
                    g *= (1.0 + excess * (hdrCrimsonBoost - 1.0) * 0.45)
                    b *= (1.0 + excess * (hdrCrimsonBoost - 1.0) * 0.45)
                }
            }
            lineBuf[x] = Float16(a).bitPattern.littleEndian
            lineBuf[w + x] = Float16(b).bitPattern.littleEndian
            lineBuf[2 * w + x] = Float16(g).bitPattern.littleEndian
            lineBuf[3 * w + x] = Float16(r).bitPattern.littleEndian
        }
        lineBuf.withUnsafeBytes { out.append(contentsOf: $0) }
    }

    try out.write(to: URL(fileURLWithPath: dstPath))
}

// Helper to composite a source PNG into an exact 1920x1080 canvas (with optional circular vignette feather for seamless obsidian blending)
func compositeTo1080p(srcPath: String, outName: String, drawRect: CGRect, softCircleFeather: Bool = false) {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: srcPath) as CFURL, nil),
          let cgImg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        fatalError("Cannot load \(srcPath)")
    }
    let ctx = makeContext()
    ctx.interpolationQuality = .high
    // CoreGraphics y is bottom-up
    let cgRect = CGRect(x: drawRect.origin.x, y: CGFloat(H) - drawRect.origin.y - drawRect.size.height, width: drawRect.size.width, height: drawRect.size.height)
    if softCircleFeather {
        // Clip softly to a rounded circle so the burger floats over the obsidian studio grid with zero box edges
        let path = CGPath(ellipseIn: cgRect.insetBy(dx: 14, dy: 14), transform: nil)
        ctx.addPath(path)
        ctx.clip()
    }
    ctx.draw(cgImg, in: cgRect)
    savePNG(ctx, name: outName)
}

compositeTo1080p(srcPath: "promo/assets/blood_burger_hero.png", outName: "burger_center_1080.png", drawRect: CGRect(x: 590, y: 76, width: 740, height: 740), softCircleFeather: true)
compositeTo1080p(srcPath: "promo/assets/blood_burger_hero.png", outName: "burger_left_1080.png", drawRect: CGRect(x: 110, y: 200, width: 680, height: 680), softCircleFeather: true)
compositeTo1080p(srcPath: "promo/assets/blood_purge_scene.png", outName: "purge_scene_1080.png", drawRect: CGRect(x: 0, y: 0, width: 1920, height: 1080), softCircleFeather: false)

let exrDir = URL(fileURLWithPath: "promo/assets/exr", isDirectory: true)
try FileManager.default.createDirectory(at: exrDir, withIntermediateDirectories: true)

let pairs: [(String, String, Float)] = [
    ("promo/assets/plates/bg_obsidian.png", "promo/assets/exr/bg_obsidian.exr", 1.0),
    ("promo/assets/plates/burger_center_1080.png", "promo/assets/exr/burger_center.exr", 2.2),
    ("promo/assets/plates/burger_left_1080.png", "promo/assets/exr/burger_left.exr", 2.2),
    ("promo/assets/plates/purge_scene_1080.png", "promo/assets/exr/blood_purge_scene.exr", 2.6),
    ("promo/assets/plates/overlay_beat1.png", "promo/assets/exr/overlay_beat1.exr", 1.0),
    ("promo/assets/plates/overlay_beat2.png", "promo/assets/exr/overlay_beat2.exr", 1.0),
    ("promo/assets/plates/overlay_beat3.png", "promo/assets/exr/overlay_beat3.exr", 1.0)
]
for (src, dst, boost) in pairs {
    try writeLinearEXR(fromPNGPath: src, toEXRPath: dst, hdrCrimsonBoost: boost)
}
print("Generated 1080p RGBA plates + 10s stereo WAV soundtrack + 7 linear HDR EXRs.")
