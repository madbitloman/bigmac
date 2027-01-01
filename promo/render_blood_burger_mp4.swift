import Foundation
import CoreGraphics
import CoreImage
import ImageIO

let W = 1920
let H = 1080
let FPS = 60
let TOTAL_FRAMES = 600

func loadCGImage(_ path: String) -> CGImage {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        fatalError("Failed to load image: \(path)")
    }
    return img
}

let bgObsidian = loadCGImage("promo/assets/plates/bg_obsidian.png")
let burgerHero = loadCGImage("promo/assets/blood_burger_hero.png")
// Pre-feather the Blood Burger edges radially so it melts seamlessly into the obsidian void
let burgerHeroFeathered: CGImage = {
    let w = burgerHero.width
    let h = burgerHero.height
    let cs = CGColorSpaceCreateDeviceRGB()
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let c = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.draw(burgerHero, in: CGRect(x: 0, y: 0, width: w, height: h))
    let cx = Double(w) * 0.5
    let cy = Double(h) * 0.5
    let rInner = Double(min(w, h)) * 0.32
    let rOuter = Double(min(w, h)) * 0.48
    for y in 0..<h {
        let dy = Double(y) - cy
        for x in 0..<w {
            let dx = Double(x) - cx
            let dist = sqrt(dx * dx + dy * dy)
            let radial = 1.0 - max(0.0, min(1.0, (dist - rInner) / (rOuter - rInner)))
            let smooth = radial * radial * (3.0 - 2.0 * radial)
            let idx = (y * w + x) * 4
            let r = Double(px[idx])
            let g = Double(px[idx + 1])
            let b = Double(px[idx + 2])
            let lum = max(r, max(g, b)) / 255.0
            // Also fade pure-black outer backdrop pixels smoothly into alpha
            let darkFade = max(0.0, min(1.0, (lum - 0.03) / 0.09))
            let a = (dist < rInner * 0.85) ? 1.0 : (smooth * (0.25 + 0.75 * darkFade))
            px[idx] = UInt8(max(0, min(255, Int((r * a).rounded()))))
            px[idx + 1] = UInt8(max(0, min(255, Int((g * a).rounded()))))
            px[idx + 2] = UInt8(max(0, min(255, Int((b * a).rounded()))))
            px[idx + 3] = UInt8(max(0, min(255, Int((255.0 * a).rounded()))))
        }
    }
    return c.makeImage()!
}()
let purgeScene = loadCGImage("promo/assets/blood_purge_scene.png")
let hudBeat1 = loadCGImage("promo/assets/plates/overlay_beat1.png")
let hudBeat2 = loadCGImage("promo/assets/plates/overlay_beat2.png")
let hudBeat3 = loadCGImage("promo/assets/plates/overlay_beat3.png")

func clamp01(_ x: Double) -> Double { max(0.0, min(1.0, x)) }
func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let t = clamp01((x - a) / max(1e-6, b - a))
    return t * t * (3.0 - 2.0 * t)
}
func easeOutCubic(_ x: Double) -> Double {
    let t = clamp01(x)
    return 1.0 - pow(1.0 - t, 3.0)
}

struct Particle {
    let x0: Double
    let y0: Double
    let vx: Double
    let vy: Double
    let size: Double
    let phase: Double
    let isEmerald: Bool
}

// Deterministic particle bank (embers + vaporized malware sparks)
var rng: UInt64 = 0xB100D_B046E2
func rand01() -> Double {
    rng = rng &* 6364136223846793005 &+ 1442695040888963407
    return Double((rng >> 33) & 0x7FFFFFFF) / Double(0x7FFFFFFF)
}

let embers: [Particle] = (0..<52).map { _ in
    Particle(
        x0: 420 + rand01() * 1080,
        y0: 120 + rand01() * 880,
        vx: (rand01() - 0.5) * 45,
        vy: 55 + rand01() * 135,
        size: 2.0 + rand01() * 5.0,
        phase: rand01() * 6.283,
        isEmerald: false
    )
}

let sparks: [Particle] = (0..<90).map { i in
    let ang = rand01() * Double.pi * 2.0
    let spd = 90 + rand01() * 340
    return Particle(
        x0: 960 + (rand01() - 0.5) * 320,
        y0: 320 + (rand01() - 0.5) * 190,
        vx: cos(ang) * spd,
        vy: sin(ang) * spd + 60,
        size: 2.2 + rand01() * 5.5,
        phase: rand01() * 3.5,
        isEmerald: (i % 3 != 0)
    )
}

let cs = CGColorSpaceCreateDeviceRGB()

func renderFrame(_ f: Int) -> Data {
    let t = Double(f) / Double(FPS)
    var buf = Data(count: W * H * 4)
    buf.withUnsafeMutableBytes { raw in
        let ctx = CGContext(
            data: raw.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        ctx.interpolationQuality = .high

        // Ground fill
        ctx.setFillColor(CGColor(colorSpace: cs, components: [0.027, 0.035, 0.031, 1.0])!)
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))

        if f < 192 {
            // BEAT 1: BLOOD BURGER AWAKENS (0.0s -> 3.2s)
            let u = Double(f) / 192.0
            let fadeIn = smoothstep(0.0, 22.0, Double(f))
            let fadeOut = 1.0 - smoothstep(176.0, 192.0, Double(f))
            let alpha = fadeIn * fadeOut

            ctx.draw(bgObsidian, in: CGRect(x: 0, y: 0, width: W, height: H))

            // Heartbeat crimson glow pulse synced to 0.35s, 1.35s, 2.35s
            var pulse = 0.0
            for hb in [0.35, 1.35, 2.35] {
                let dt = t - hb
                if dt >= 0 && dt < 0.7 { pulse = max(pulse, exp(-dt * 5.5)) }
            }
            let rise = smoothstep(2.35, 3.20, t)

            // Pulsing crimson studio radial halo behind the Blood Burger
            let haloA = CGFloat((0.26 + 0.34 * pulse + 0.42 * rise) * alpha)
            let haloColors = [
                CGColor(colorSpace: cs, components: [0.98, 0.16, 0.24, haloA])!,
                CGColor(colorSpace: cs, components: [0.55, 0.04, 0.09, haloA * 0.45])!,
                CGColor(colorSpace: cs, components: [0.027, 0.035, 0.031, 0.0])!
            ] as CFArray
            if let grad = CGGradient(colorsSpace: cs, colors: haloColors, locations: [0.0, 0.45, 1.0]) {
                ctx.saveGState()
                ctx.setBlendMode(.screen)
                ctx.drawRadialGradient(
                    grad,
                    startCenter: CGPoint(x: 960, y: 620), startRadius: 30,
                    endCenter: CGPoint(x: 960, y: 620), endRadius: CGFloat(460 + pulse * 140 + rise * 220),
                    options: []
                )
                ctx.restoreGState()
            }

            // Rotating precision crimson radar ring
            ctx.saveGState()
            ctx.translateBy(x: 960, y: 620)
            ctx.rotate(by: CGFloat(t * 0.22))
            ctx.setStrokeColor(CGColor(colorSpace: cs, components: [0.93, 0.28, 0.34, CGFloat(0.28 * alpha)])!)
            ctx.setLineWidth(2.0)
            ctx.setLineDash(phase: 0, lengths: [22, 14])
            ctx.strokeEllipse(in: CGRect(x: -360, y: -360, width: 720, height: 720))
            ctx.restoreGState()

            // Blood Burger Hero emblem with circular soft clip + smooth push-in + heartbeat scale kick
            let scale = 0.85 + 0.17 * easeOutCubic(u) + 0.028 * pulse + 0.05 * rise
            let floatY = sin(t * 2.1) * 9.0 + (1.0 - easeOutCubic(u)) * -26.0
            let dim = 730.0 * scale
            let rect = CGRect(x: 960.0 - dim / 2.0, y: 620.0 - dim / 2.0 + floatY, width: dim, height: dim)
            ctx.saveGState()
            ctx.setAlpha(CGFloat(alpha))
            ctx.draw(burgerHeroFeathered, in: rect)
            ctx.restoreGState()

            // Floating molten crimson embers
            ctx.saveGState()
            ctx.setBlendMode(.screen)
            for e in embers {
                let py = (e.y0 + t * e.vy).truncatingRemainder(dividingBy: 1120.0) - 20.0
                let px = e.x0 + sin(t * 2.3 + e.phase) * 28.0 + t * e.vx * 0.2
                let tw = (0.55 + 0.45 * sin(t * 6.0 + e.phase)) * alpha
                let r = CGFloat(e.size * (1.0 + pulse * 0.35))
                ctx.setFillColor(CGColor(colorSpace: cs, components: [1.0, 0.32, 0.38, CGFloat(tw * 0.85)])!)
                ctx.fillEllipse(in: CGRect(x: px - Double(r), y: py - Double(r), width: Double(r * 2), height: Double(r * 2)))
            }
            ctx.restoreGState()

            // HUD Beat 1 slide-up
            let hudA = smoothstep(10.0, 34.0, Double(f)) * fadeOut
            let hudY = (1.0 - easeOutCubic(Double(f - 10) / 28.0)) * -18.0
            ctx.saveGState()
            ctx.setAlpha(CGFloat(hudA))
            ctx.draw(hudBeat1, in: CGRect(x: 0, y: hudY, width: Double(W), height: Double(H)))
            ctx.restoreGState()

            // Pre-cut crimson flash riser
            if rise > 0.01 {
                ctx.saveGState()
                ctx.setBlendMode(.screen)
                ctx.setFillColor(CGColor(colorSpace: cs, components: [0.95, 0.18, 0.25, CGFloat(rise * rise * 0.55)])!)
                ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
                ctx.restoreGState()
            }
        } else if f < 432 {
            // BEAT 2: KILL MALWARE. VAPORIZE DEV JUNK. (3.2s -> 7.2s)
            let lf = f - 192
            let lt = Double(lf) / Double(FPS)
            let u = Double(lf) / 240.0
            let fadeIn = smoothstep(0.0, 8.0, Double(lf))
            let fadeOut = 1.0 - smoothstep(224.0, 240.0, Double(lf))
            let alpha = fadeIn * fadeOut

            // Impact recoil + smooth cinematic zoom
            let recoil = exp(-lt * 9.0) * sin(lt * 48.0)
            let zoom = 1.15 - 0.12 * easeOutCubic(min(1.0, lt / 0.55)) + 0.08 * u
            let sx = Double(W) * zoom
            let sy = Double(H) * zoom
            let ox = (Double(W) - sx) * 0.5 + recoil * 14.0
            let oy = (Double(H) - sy) * 0.5 + recoil * 9.0

            ctx.saveGState()
            ctx.setAlpha(CGFloat(alpha))
            ctx.draw(purgeScene, in: CGRect(x: ox, y: oy, width: sx, height: sy))
            ctx.restoreGState()

            // Live pulsing crimson laser core bloom + sweeping energy beam
            let beamFlicker = 0.72 + 0.28 * sin(lt * 34.0) * cos(lt * 19.0)
            let beamGradColors = [
                CGColor(colorSpace: cs, components: [1.0, 0.48, 0.52, CGFloat(0.55 * beamFlicker * alpha)])!,
                CGColor(colorSpace: cs, components: [0.95, 0.12, 0.22, CGFloat(0.28 * beamFlicker * alpha)])!,
                CGColor(colorSpace: cs, components: [0.95, 0.12, 0.22, 0.0])!
            ] as CFArray
            if let bGrad = CGGradient(colorsSpace: cs, colors: beamGradColors, locations: [0.0, 0.35, 1.0]) {
                ctx.saveGState()
                ctx.setBlendMode(.screen)
                ctx.drawRadialGradient(
                    bGrad,
                    startCenter: CGPoint(x: 960, y: 410), startRadius: 15,
                    endCenter: CGPoint(x: 960, y: 410), endRadius: CGFloat(390 + 75 * beamFlicker),
                    options: []
                )
                ctx.restoreGState()
            }

            // Animated emerald & crimson vaporizing sparks exploding from malware/junk impact zone
            ctx.saveGState()
            ctx.setBlendMode(.screen)
            for s in sparks {
                let cycle = (lt + s.phase).truncatingRemainder(dividingBy: 1.45)
                let life = clamp01(1.0 - cycle / 1.45)
                let px = s.x0 + s.vx * cycle
                let py = s.y0 + s.vy * cycle - 110.0 * cycle * cycle
                let r = CGFloat(s.size * (0.4 + 0.8 * life))
                if s.isEmerald {
                    ctx.setFillColor(CGColor(colorSpace: cs, components: [0.35, 0.96, 0.66, CGFloat(life * 0.92 * alpha)])!)
                } else {
                    ctx.setFillColor(CGColor(colorSpace: cs, components: [1.0, 0.28, 0.36, CGFloat(life * 0.92 * alpha)])!)
                }
                ctx.fillEllipse(in: CGRect(x: px - Double(r), y: py - Double(r), width: Double(r * 2), height: Double(r * 2)))
            }
            ctx.restoreGState()

            // Initial impact flash on cut
            let impactFlash = exp(-lt * 7.5)
            if impactFlash > 0.01 {
                ctx.saveGState()
                ctx.setBlendMode(.screen)
                ctx.setFillColor(CGColor(colorSpace: cs, components: [1.0, 0.38, 0.42, CGFloat(impactFlash * 0.72)])!)
                ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
                ctx.restoreGState()
            }

            // Beat 2 HUD telemetry overlay
            let hudA = smoothstep(10.0, 26.0, Double(lf)) * fadeOut
            let hudY = (1.0 - easeOutCubic(Double(lf - 10) / 24.0)) * -14.0
            ctx.saveGState()
            ctx.setAlpha(CGFloat(hudA))
            ctx.draw(hudBeat2, in: CGRect(x: 0, y: hudY, width: Double(W), height: Double(H)))
            ctx.restoreGState()
        } else {
            // BEAT 3: MAC STERILE — BIGMAC BLOOD EDITION (7.2s -> 10.0s)
            let lf = f - 432
            let lt = Double(lf) / Double(FPS)
            let u = Double(lf) / 168.0
            let fadeIn = smoothstep(0.0, 18.0, Double(lf))
            let fadeOut = 1.0 - smoothstep(152.0, 168.0, Double(lf))
            let alpha = fadeIn * fadeOut

            ctx.draw(bgObsidian, in: CGRect(x: 0, y: 0, width: W, height: H))

            // Sterile emerald ambient wash on right + warm crimson halo behind left Blood Burger
            let emColors = [
                CGColor(colorSpace: cs, components: [0.14, 0.52, 0.34, CGFloat(0.26 * alpha)])!,
                CGColor(colorSpace: cs, components: [0.027, 0.035, 0.031, 0.0])!
            ] as CFArray
            if let emGrad = CGGradient(colorsSpace: cs, colors: emColors, locations: [0.0, 1.0]) {
                ctx.saveGState()
                ctx.setBlendMode(.screen)
                ctx.drawRadialGradient(
                    emGrad,
                    startCenter: CGPoint(x: 1360, y: 540), startRadius: 40,
                    endCenter: CGPoint(x: 1360, y: 540), endRadius: 720,
                    options: []
                )
                ctx.restoreGState()
            }

            let crimColors = [
                CGColor(colorSpace: cs, components: [0.92, 0.20, 0.28, CGFloat(0.32 * alpha)])!,
                CGColor(colorSpace: cs, components: [0.027, 0.035, 0.031, 0.0])!
            ] as CFArray
            if let cGrad = CGGradient(colorsSpace: cs, colors: crimColors, locations: [0.0, 1.0]) {
                ctx.saveGState()
                ctx.setBlendMode(.screen)
                ctx.drawRadialGradient(
                    cGrad,
                    startCenter: CGPoint(x: 450, y: 540), startRadius: 20,
                    endCenter: CGPoint(x: 450, y: 540), endRadius: 460,
                    options: []
                )
                ctx.restoreGState()
            }

            // Floating Blood Burger hero-left
            let scale = 0.90 + 0.12 * easeOutCubic(u)
            let dim = 680.0 * scale
            let floatY = sin(lt * 2.2) * 8.0
            let rect = CGRect(x: 450.0 - dim / 2.0, y: 540.0 - dim / 2.0 + floatY, width: dim, height: dim)
            ctx.saveGState()
            ctx.setAlpha(CGFloat(alpha))
            ctx.draw(burgerHeroFeathered, in: rect)
            ctx.restoreGState()

            // Emerald sterile flash on transition
            let flash = exp(-lt * 6.5)
            if flash > 0.01 {
                ctx.saveGState()
                ctx.setBlendMode(.screen)
                ctx.setFillColor(CGColor(colorSpace: cs, components: [0.35, 0.88, 0.62, CGFloat(flash * 0.45)])!)
                ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
                ctx.restoreGState()
            }

            // End card slide-in from right
            let hudA = smoothstep(4.0, 24.0, Double(lf)) * fadeOut
            let hudX = (1.0 - easeOutCubic(Double(lf) / 28.0)) * 42.0
            ctx.saveGState()
            ctx.setAlpha(CGFloat(hudA))
            ctx.draw(hudBeat3, in: CGRect(x: hudX, y: 0, width: Double(W), height: Double(H)))
            ctx.restoreGState()
        }
    }
    return buf
}

// Pipe 600 raw RGBA frames directly into ffmpeg H.264 1080p60 + WAV audio
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
proc.arguments = [
    "-y",
    "-f", "rawvideo",
    "-pix_fmt", "rgba",
    "-s", "\(W)x\(H)",
    "-r", "\(FPS)",
    "-i", "pipe:0",
    "-i", "promo/assets/blood_burger_audio.wav",
    "-c:v", "libx264",
    "-profile:v", "high",
    "-pix_fmt", "yuv420p",
    "-crf", "16",
    "-preset", "medium",
    "-c:a", "aac",
    "-b:a", "192k",
    "-shortest",
    "-movflags", "+faststart",
    "promo/bigmac-blood-burger.mp4",
    "-loglevel", "error"
]

let pipe = Pipe()
proc.standardInput = pipe
try proc.run()

let fh = pipe.fileHandleForWriting
// Render in parallel batches of 16 frames across Apple Silicon cores, write sequentially
let batchSize = 16
var f = 0
while f < TOTAL_FRAMES {
    let count = min(batchSize, TOTAL_FRAMES - f)
    var results = [Data](repeating: Data(), count: count)
    let startF = f
    DispatchQueue.concurrentPerform(iterations: count) { idx in
        results[idx] = renderFrame(startF + idx)
    }
    for d in results {
        fh.write(d)
    }
    f += count
}
try fh.close()
proc.waitUntilExit()
if proc.terminationStatus != 0 {
    fputs("ffmpeg failed with status \(proc.terminationStatus)\n", stderr)
    exit(1)
}
print("Rendered promo/bigmac-blood-burger.mp4 (1920x1080 @ 60fps, 10.0s, H.264 + AAC)")
