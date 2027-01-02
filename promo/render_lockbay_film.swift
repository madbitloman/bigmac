#!/usr/bin/env swift
import Foundation
import CoreGraphics
import ImageIO
import AppKit

// Renders Lockbay's 18-second 1920x1080@60fps launch film + synthesized industrial audio WAV.
// Streams raw RGBA frames directly to stdout for zero-disk piping into ffmpeg.

let W = 1920
let H = 1080
let FPS = 60
let DURATION = 18.0
let TOTAL_FRAMES = Int(DURATION * Double(FPS))

func loadImage(_ path: String) -> CGImage {
    let url = URL(fileURLWithPath: path)
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        fatalError("Failed to load image: \(path)")
    }
    return img
}

func loadSequence(_ dir: String) -> [CGImage] {
    (0..<24).map { loadImage(String(format: "%@/frame_%02d.png", dir, $0)) }
}

func easeOutCubic(_ t: Double) -> Double {
    let x = min(max(t, 0), 1)
    return 1.0 - pow(1.0 - x, 3.0)
}

func clamp01(_ t: Double) -> Double { min(max(t, 0), 1) }

func writeAudioWAV(path: String) throws {
    let sr = 48000
    let n = Int(DURATION * Double(sr))
    var pcm = [Int16](repeating: 0, count: n * 2)
    let cutTimes: [Double] = [0.05, 3.5, 7.0, 10.5, 14.0]

    for i in 0..<n {
        let t = Double(i) / Double(sr)
        // Fade in/out envelope
        let env = min(clamp01(t / 0.6), clamp01((DURATION - t) / 1.2))

        // Deep matte industrial sub-bass bed (55 Hz + 82.4 Hz subtle fifth + slow LFO)
        let lfo = 0.72 + 0.28 * sin(2.0 * .pi * 0.22 * t)
        var sample = (sin(2.0 * .pi * 55.0 * t) * 0.16 + sin(2.0 * .pi * 110.0 * t) * 0.05 + sin(2.0 * .pi * 82.41 * t) * 0.04) * lfo

        // Scene-cut mechanical airlock click & thump
        for ct in cutTimes {
            let dt = t - ct
            if dt >= 0 && dt < 0.35 {
                let thump = sin(2.0 * .pi * (95.0 - 55.0 * dt / 0.35) * dt) * exp(-dt * 14.0) * 0.42
                let click = sin(2.0 * .pi * 1480.0 * dt) * exp(-dt * 48.0) * 0.14
                sample += thump + click
            }
        }

        // Subtle sweeping resonance during the 3 containment chambers (3.5s..14.0s)
        if t >= 3.5 && t < 14.0 {
            let local = (t - 3.5).truncatingRemainder(dividingBy: 3.5) / 3.5
            let freq = 140.0 + local * 260.0
            let swell = sin(.pi * local)
            sample += sin(2.0 * .pi * freq * t) * 0.045 * swell
        }

        // Clean phosphor-emerald lock confirmation chime at 14.25s
        if t >= 14.25 && t < 16.5 {
            let dt = t - 14.25
            let chime = (sin(2.0 * .pi * 440.0 * dt) * 0.14 + sin(2.0 * .pi * 659.25 * dt) * 0.11 + sin(2.0 * .pi * 880.0 * dt) * 0.07) * exp(-dt * 2.1)
            sample += chime
        }

        let s = max(-0.92, min(0.92, sample * env))
        let val = Int16(s * 32767.0)
        pcm[i * 2] = val
        pcm[i * 2 + 1] = val
    }

    var data = Data()
    let dataSize = UInt32(pcm.count * 2)
    let fileSize = 36 + dataSize
    func appendLE<T: FixedWidthInteger>(_ v: T) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
    data.append("RIFF".data(using: .ascii)!)
    appendLE(fileSize)
    data.append("WAVEfmt ".data(using: .ascii)!)
    appendLE(UInt32(16))
    appendLE(UInt16(1)) // PCM
    appendLE(UInt16(2)) // stereo
    appendLE(UInt32(sr))
    appendLE(UInt32(sr * 4))
    appendLE(UInt16(4))
    appendLE(UInt16(16))
    data.append("data".data(using: .ascii)!)
    appendLE(dataSize)
    pcm.withUnsafeBufferPointer { buf in
        data.append(UnsafeBufferPointer(start: UnsafeRawPointer(buf.baseAddress!).assumingMemoryBound(to: UInt8.self), count: Int(dataSize)))
    }
    try data.write(to: URL(fileURLWithPath: path))
}

let root = FileManager.default.currentDirectoryPath
let args = CommandLine.arguments

if args.contains("--audio-only") {
    try writeAudioWAV(path: "\(root)/promo/lockbay-audio.wav")
    exit(0)
}

let appIcon = loadImage("\(root)/Resources/AppIcon.png")
let seqSweep = loadSequence("\(root)/Resources/Assets/purge_sweep")
let seqAirlock = loadSequence("\(root)/Resources/Assets/purge_airlock")
let seqShred = loadSequence("\(root)/Resources/Assets/purge_shred")
let seqRelief = loadSequence("\(root)/Resources/Assets/lockbay_relief")

let cs = CGColorSpaceCreateDeviceRGB()
var pixels = [UInt8](repeating: 0, count: W * H * 4)
guard let ctx = CGContext(
    data: &pixels,
    width: W,
    height: H,
    bitsPerComponent: 8,
    bytesPerRow: W * 4,
    space: cs,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else { fatalError("CGContext failed") }

func drawText(_ text: String, x: CGFloat, yTop: CGFloat, w: CGFloat, size: CGFloat, color: NSColor, weight: NSFont.Weight, mono: Bool = false, align: NSTextAlignment = .center, kern: CGFloat = 0.0) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
    let para = NSMutableParagraphStyle()
    para.alignment = align
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: color,
        .paragraphStyle: para,
        .kern: kern,
    ]
    let rect = NSRect(x: x, y: CGFloat(H) - yTop - size * 1.35, width: w, height: size * 1.6)
    (text as NSString).draw(in: rect, withAttributes: attrs)
    NSGraphicsContext.restoreGraphicsState()
}

func drawBackdropGrid(_ t: Double) {
    ctx.setFillColor(CGColor(srgbRed: 0.043, green: 0.047, blue: 0.052, alpha: 1.0))
    ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))

    // Subtle matte-graphite schematic grid
    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.032))
    ctx.setLineWidth(1.0)
    for gx in stride(from: 60, to: W, by: 60) {
        ctx.move(to: CGPoint(x: gx, y: 0))
        ctx.addLine(to: CGPoint(x: gx, y: H))
    }
    for gy in stride(from: 60, to: H, by: 60) {
        ctx.move(to: CGPoint(x: 0, y: gy))
        ctx.addLine(to: CGPoint(x: W, y: gy))
    }
    ctx.strokePath()

    // Subtle top/bottom telemetry hairline
    ctx.setStrokeColor(CGColor(srgbRed: 0.345, green: 0.800, blue: 0.557, alpha: 0.16))
    ctx.move(to: CGPoint(x: 84, y: CGFloat(H) - 64))
    ctx.addLine(to: CGPoint(x: CGFloat(W) - 84, y: CGFloat(H) - 64))
    ctx.move(to: CGPoint(x: 84, y: 64))
    ctx.addLine(to: CGPoint(x: CGFloat(W) - 84, y: 64))
    ctx.strokePath()

    let cMuted = NSColor(srgbRed: 0.52, green: 0.56, blue: 0.58, alpha: 0.75)
    drawText("LOCKBAY // 0.4.0", x: 84, yTop: 28, w: 400, size: 16, color: cMuted, weight: .semibold, mono: true, align: .left, kern: 2.2)
    drawText(String(format: "TC %05.2FS · NATIVE BLOOD ENGINE", t), x: CGFloat(W) - 520, yTop: 28, w: 436, size: 16, color: cMuted, weight: .medium, mono: true, align: .right, kern: 1.6)
}

func drawChamberScene(_ seq: [CGImage], localT: Double, duration: Double, kicker: String, headline: String, subline: String, accent: NSColor) {
    let u = clamp01(localT / duration)
    let enter = easeOutCubic(localT / 0.35)
    let fi = min(23, Int(u * 23.99))

    // Draw crisp CRT chamber framed at 1420x656 centered with subtle push-in zoom
    let zoom = 1.0 + u * 0.032
    let bw = 1380.0 * zoom
    let bh = 638.0 * zoom
    let bx = (Double(W) - bw) * 0.5
    let by = (Double(H) - bh) * 0.5 - 12.0

    // Outer recessed bevel card
    ctx.saveGState()
    let frameRect = CGRect(x: bx - 10, y: by - 10, width: bw + 20, height: bh + 20)
    let path = CGPath(roundedRect: frameRect, cornerWidth: 18, cornerHeight: 18, transform: nil)
    ctx.addPath(path)
    ctx.setFillColor(CGColor(srgbRed: 0.026, green: 0.032, blue: 0.030, alpha: 1.0))
    ctx.fillPath()
    ctx.addPath(path)
    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14))
    ctx.setLineWidth(1.5)
    ctx.strokePath()

    let imgRect = CGRect(x: bx, y: by, width: bw, height: bh)
    let clipPath = CGPath(roundedRect: imgRect, cornerWidth: 12, cornerHeight: 12, transform: nil)
    ctx.addPath(clipPath)
    ctx.clip()
    ctx.interpolationQuality = .high
    ctx.draw(seq[fi], in: imgRect)
    ctx.restoreGState()

    // Kicker + Headline below chamber
    let cWhite = NSColor(srgbRed: 0.94, green: 0.95, blue: 0.96, alpha: CGFloat(enter))
    let cSub = NSColor(srgbRed: 0.62, green: 0.66, blue: 0.68, alpha: CGFloat(enter))
    drawText(kicker, x: 160, yTop: 94, w: CGFloat(W) - 320, size: 18, color: accent.withAlphaComponent(CGFloat(enter)), weight: .bold, mono: true, align: .center, kern: 3.0)
    drawText(headline, x: 120, yTop: 892 + CGFloat((1.0 - enter) * 18.0), w: CGFloat(W) - 240, size: 42, color: cWhite, weight: .bold, mono: false, align: .center, kern: -0.6)
    drawText(subline, x: 160, yTop: 952, w: CGFloat(W) - 320, size: 21, color: cSub, weight: .medium, mono: true, align: .center, kern: 1.2)
}

let cEmerald = NSColor(srgbRed: 0.345, green: 0.800, blue: 0.557, alpha: 1.0)
let cAmber = NSColor(srgbRed: 0.886, green: 0.698, blue: 0.361, alpha: 1.0)
let cCyan = NSColor(srgbRed: 0.420, green: 0.760, blue: 0.920, alpha: 1.0)
let outHandle = FileHandle.standardOutput

for f in 0..<TOTAL_FRAMES {
    let t = Double(f) / Double(FPS)
    drawBackdropGrid(t)

    if t < 3.5 {
        // Scene 1: Hero Lockbay Airlock Icon Reveal
        let e = easeOutCubic(t / 0.85)
        let iconSz = 310.0 * (0.90 + 0.10 * e)
        let ix = (Double(W) - iconSz) * 0.5
        let iy = Double(H) * 0.5 - 40.0

        // Soft emerald radial halo behind icon
        ctx.saveGState()
        let glowRect = CGRect(x: ix - 70, y: iy - 70, width: iconSz + 140, height: iconSz + 140)
        if let grad = CGGradient(
            colorsSpace: cs,
            colors: [
                CGColor(srgbRed: 0.345, green: 0.800, blue: 0.557, alpha: 0.22 * e),
                CGColor(srgbRed: 0.345, green: 0.800, blue: 0.557, alpha: 0.0),
            ] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawRadialGradient(
                grad,
                startCenter: CGPoint(x: glowRect.midX, y: glowRect.midY),
                startRadius: 20,
                endCenter: CGPoint(x: glowRect.midX, y: glowRect.midY),
                endRadius: CGFloat(iconSz * 0.78),
                options: []
            )
        }
        let iRect = CGRect(x: ix, y: iy, width: iconSz, height: iconSz)
        let iClip = CGPath(roundedRect: iRect, cornerWidth: CGFloat(iconSz * 0.225), cornerHeight: CGFloat(iconSz * 0.225), transform: nil)
        ctx.addPath(iClip)
        ctx.clip()
        ctx.interpolationQuality = .high
        ctx.draw(appIcon, in: iRect)
        ctx.restoreGState()

        // Vertical emerald scan sweep across hero icon (0.6s..1.7s)
        if t > 0.5 && t < 1.8 {
            let su = (t - 0.5) / 1.3
            let sy = iy + iconSz * (1.0 - su)
            ctx.setStrokeColor(CGColor(srgbRed: 0.345, green: 0.800, blue: 0.557, alpha: 0.65 * sin(.pi * su)))
            ctx.setLineWidth(2.5)
            ctx.move(to: CGPoint(x: ix - 40, y: sy))
            ctx.addLine(to: CGPoint(x: ix + iconSz + 40, y: sy))
            ctx.strokePath()
        }

        let te = easeOutCubic((t - 0.35) / 0.7)
        let cWhite = NSColor(srgbRed: 0.96, green: 0.97, blue: 0.98, alpha: CGFloat(te))
        let cSub = NSColor(srgbRed: 0.64, green: 0.68, blue: 0.70, alpha: CGFloat(te))
        drawText("LOCKBAY", x: 120, yTop: 640 + CGFloat((1.0 - te) * 16.0), w: CGFloat(W) - 240, size: 78, color: cWhite, weight: .bold, mono: false, align: .center, kern: 8.0)
        drawText("LOCAL CONTAINMENT, DEV CLEANER & AGENT DEFENSE", x: 120, yTop: 745, w: CGFloat(W) - 240, size: 22, color: cEmerald.withAlphaComponent(CGFloat(te)), weight: .semibold, mono: true, align: .center, kern: 2.8)
        drawText("Native Blood engine for macOS & Windows · Zero telemetry · Reversible by default", x: 160, yTop: 794, w: CGFloat(W) - 320, size: 24, color: cSub, weight: .regular, mono: false, align: .center, kern: 0.2)
    } else if t < 7.0 {
        // Scene 2: Chamber 07 — Dev Cleaner & Storage Purge
        drawChamberScene(
            seqSweep,
            localT: t - 3.5,
            duration: 3.5,
            kicker: "UNIT // LOCKBAY-07 · DEV CLEANER",
            headline: "Reclaim gigabytes of Xcode, Docker & Git waste",
            subline: "DERIVED DATA · ARCHIVES · SIMULATORS · WORKTREES · PHYSICAL APFS SIZING",
            accent: cEmerald
        )
    } else if t < 10.5 {
        // Scene 3: Chamber 08 — Apps & Browser Extension Audit
        drawChamberScene(
            seqAirlock,
            localT: t - 7.0,
            duration: 3.5,
            kicker: "UNIT // LOCKBAY-08 · EXTENSIONS & APPS",
            headline: "Audit and eject risky browser extensions in one click",
            subline: "CHROME · OPERA · BRAVE · EDGE · FIREFOX · SAFARI · SPOTLIGHT UNUSED APPS",
            accent: cCyan
        )
    } else if t < 14.0 {
        // Scene 4: Chamber 09 — ARTEX Agent Defense & Impossible-Tetris Honeypot
        drawChamberScene(
            seqShred,
            localT: t - 10.5,
            duration: 3.5,
            kicker: "UNIT // LOCKBAY-09 · ARTEX AGENT DEFENSE",
            headline: "Isolate rogue processes & trap automated scanners",
            subline: "SIGSTOP ISOLATE · MCP SECURITY AUDIT · IMPOSSIBLE-TETRIS MCP HONEYPOT",
            accent: cAmber
        )
    } else {
        // Scene 5: End Card — Lockbay Airlock Seal + lockbay.app
        let lt = t - 14.0
        let e = easeOutCubic(lt / 0.7)
        let fi = min(23, Int(clamp01(lt / 1.4) * 23.99))

        let rSz = 260.0
        let rx = (Double(W) - rSz) * 0.5
        let ry = Double(H) * 0.5 - 10.0
        ctx.interpolationQuality = .high
        ctx.draw(seqRelief[fi], in: CGRect(x: rx, y: ry, width: rSz, height: rSz))

        let cWhite = NSColor(srgbRed: 0.96, green: 0.97, blue: 0.98, alpha: CGFloat(e))
        let cSub = NSColor(srgbRed: 0.64, green: 0.68, blue: 0.70, alpha: CGFloat(e))
        drawText("lockbay.app", x: 120, yTop: 615 + CGFloat((1.0 - e) * 14.0), w: CGFloat(W) - 240, size: 74, color: cWhite, weight: .bold, mono: true, align: .center, kern: 2.0)
        drawText("MACOS (APPLE NOTARIZED)  ·  WINDOWS (.NET 9)", x: 120, yTop: 720, w: CGFloat(W) - 240, size: 22, color: cEmerald.withAlphaComponent(CGFloat(e)), weight: .semibold, mono: true, align: .center, kern: 2.6)
        drawText("Open-source · Runs locally · Zero accounts · Zero telemetry", x: 160, yTop: 772, w: CGFloat(W) - 320, size: 24, color: cSub, weight: .regular, mono: false, align: .center, kern: 0.2)
    }

    // Write frame directly to stdout pipe
    pixels.withUnsafeBufferPointer { buf in
        outHandle.write(Data(buffer: buf))
    }

    // Also save poster frame at 1.2s if requested
    if f == 72 && args.contains("--poster") {
        if let cgImg = ctx.makeImage() {
            let pUrl = URL(fileURLWithPath: "\(root)/site/assets/lockbay-poster.jpg")
            try? FileManager.default.createDirectory(atPath: "\(root)/site/assets", withIntermediateDirectories: true)
            if let dest = CGImageDestinationCreateWithURL(pUrl as CFURL, "public.jpeg" as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, cgImg, [kCGImageDestinationLossyCompressionQuality: 0.90] as CFDictionary)
                CGImageDestinationFinalize(dest)
            }
        }
    }
}
