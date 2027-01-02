#!/usr/bin/env swift
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import AppKit

let W = 640
let H = 296
let FRAMES = 24

let bayer8: [Float] = [
     0, 32,  8, 40,  2, 34, 10, 42,
    48, 16, 56, 24, 50, 18, 58, 26,
    12, 44,  4, 36, 14, 46,  6, 38,
    60, 28, 52, 20, 62, 30, 54, 22,
     3, 35, 11, 43,  1, 33,  9, 41,
    51, 19, 59, 27, 49, 17, 57, 25,
    15, 47,  7, 39, 13, 45,  5, 37,
    63, 31, 55, 23, 61, 29, 53, 21
].map { ($0 + 0.5) / 64.0 }

@inline(__always)
func bayerAt(_ x: Int, _ y: Int) -> Float {
    let cx = (x >> 1) & 7
    let cy = (y >> 1) & 7
    return bayer8[cy * 8 + cx]
}

@inline(__always)
func clamp(_ v: Float, _ lo: Float, _ hi: Float) -> Float { min(max(v, lo), hi) }

@inline(__always)
func smoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
    let t = clamp((x - e0) / max(e1 - e0, 1e-5), 0, 1)
    return t * t * (3 - 2 * t)
}

@inline(__always)
func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> {
    a + (b - a) * clamp(t, 0, 1)
}

@inline(__always)
func sdRBox(_ px: Float, _ py: Float, _ bx: Float, _ by: Float, _ r: Float) -> Float {
    let qx = abs(px) - bx + r
    let qy = abs(py) - by + r
    let ox = max(qx, 0)
    let oy = max(qy, 0)
    return sqrt(ox * ox + oy * oy) + min(max(qx, qy), 0) - r
}

@inline(__always)
func sdChamfer(_ px: Float, _ py: Float, _ bx: Float, _ by: Float, _ c: Float) -> Float {
    let qx = abs(px) - bx
    let qy = abs(py) - by
    let boxD = max(qx, qy)
    let diag = (abs(px) + abs(py) - (bx + by - c)) * 0.70710678
    return max(boxD, diag)
}

/// Lockbay Semiotic Standard stencil emblem: chamfered airlock hatch with twin door halves & central lock bar.
@inline(__always)
func lockbayStencil(_ qx: Float, _ qy: Float) -> Bool {
    let outer = sdChamfer(qx, qy, 12.5, 10.5, 4.0)
    let inner = sdChamfer(qx, qy, 9.2, 7.2, 2.8)
    let frame = (outer <= 0 && inner >= 0)
    let seamCut = abs(qx) < 1.3 && abs(qy) < 8.5
    let leftDoor = (inner < 0) && (qx < -1.8) && (qx > -7.8) && abs(qy) < 5.2
    let rightDoor = (inner < 0) && (qx > 1.8) && (qx < 7.8) && abs(qy) < 5.2
    let lockBar = sdRBox(qx, qy, 1.1, 4.8, 0.5) < 0
    return (frame && !seamCut) || leftDoor || rightDoor || lockBar
}

@inline(__always)
func hashU32(_ n: UInt32) -> Float {
    var x = n
    x ^= x >> 16
    x &*= 0x7feb352d
    x ^= x >> 15
    x &*= 0x846ca68b
    x ^= x >> 16
    return Float(x & 0x00FFFFFF) / Float(0x01000000)
}

let inkP = SIMD3<Float>(0.894, 0.910, 0.863) // Nostromo phosphor off-white
let inkM = SIMD3<Float>(0.420, 0.470, 0.440) // muted CRT slate-green
let inkR = SIMD3<Float>(0.933, 0.329, 0.376) // bio-hazard crimson
let inkG = SIMD3<Float>(0.345, 0.800, 0.557) // sterile phosphor emerald
let inkA = SIMD3<Float>(0.886, 0.698, 0.361) // Nostromo amber
let inkC = SIMD3<Float>(0.420, 0.760, 0.920) // cryo vacuum cyan

func drawCommonFrame(
    _ x: Int, _ y: Int, _ bayer: Float, _ frame: Int, _ sterile: Float
) -> SIMD3<Float> {
    let px = Float(x)
    let py = Float(y)
    let grain = (hashU32(UInt32(x &* 1973 &+ y &* 9277 &+ frame &* 26699)) - 0.5) * 0.030
    var col = SIMD3<Float>(0.026 + grain, 0.034 + grain, 0.031 + grain)

    let dOuter = sdChamfer(px - 320, py - 148, 304, 134, 18)
    if abs(dOuter) < 1.2 && 0.78 > bayer {
        col = mix(col, sterile > 0.5 ? inkG : inkM, 0.85)
    }

    let corners: [(Float, Float)] = [(30, 26), (610, 26), (30, 270), (610, 270)]
    for (cx, cy) in corners {
        let dx = abs(px - cx), dy = abs(py - cy)
        if (dx < 5.5 && dy < 0.85) || (dy < 5.5 && dx < 0.85) {
            col = mix(col, inkP, 0.65)
        }
    }

    // Top-left Lockbay Semiotic Standard airlock stencil badge
    let bx: Float = 62, by: Float = 44
    let dBadge = sdChamfer(px - bx, py - by, 22, 19, 6)
    if dBadge <= 1.1 {
        if dBadge > -1.5 {
            if 0.85 > bayer { col = mix(col, sterile > 0.5 ? inkG : inkP, 1.0) }
        } else if lockbayStencil(px - bx, py - by) {
            let isLockSeam = abs(px - bx) < 1.4 && abs(py - by) < 5.0
            col = mix(col, isLockSeam ? inkG : inkP, 1.0)
        }
    }
    return col
}

func savePNG(pixels: inout [UInt8], width: Int, height: Int, outPath: String, overlayDraw: ((CGContext) -> Void)? = nil) throws {
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: &pixels,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { fatalError("CGContext failed") }

    if let draw = overlayDraw {
        draw(ctx)
    }

    guard let cgImg = ctx.makeImage() else { fatalError("makeImage failed") }
    let url = URL(fileURLWithPath: outPath)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("CGImageDestination failed")
    }
    CGImageDestinationAddImage(dest, cgImg, nil)
    if !CGImageDestinationFinalize(dest) { fatalError("PNG write failed: \(outPath)") }
}

func finalizeAndSave(
    pixels: inout [UInt8],
    outPath: String,
    unitLabel: String,
    subLabel: String,
    statusText: String,
    statusColor: NSColor,
    leftLabel: String,
    centerFooter: String,
    rightLabel: String
) throws {
    try savePNG(pixels: &pixels, width: W, height: H, outPath: outPath) { ctx in
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)

        let drawText: (String, CGFloat, CGFloat, CGFloat, NSColor, NSFont.Weight, NSTextAlignment, CGFloat) -> Void = { str, x, yTop, sz, color, weight, align, maxW in
            let font = NSFont.monospacedSystemFont(ofSize: sz, weight: weight)
            let para = NSMutableParagraphStyle()
            para.alignment = align
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: para,
                .kern: 1.1
            ]
            let rect = NSRect(x: x, y: CGFloat(H) - yTop - sz - 4, width: maxW, height: sz + 8)
            (str as NSString).draw(in: rect, withAttributes: attrs)
        }

        let cPhosphor = NSColor(srgbRed: 0.894, green: 0.910, blue: 0.863, alpha: 0.92)
        let cMuted = NSColor(srgbRed: 0.48, green: 0.54, blue: 0.50, alpha: 0.88)

        drawText(unitLabel, 92, 29, 10.5, cPhosphor, .semibold, .left, 200)
        drawText(subLabel, 92, 45, 8.2, cMuted, .medium, .left, 200)
        drawText(statusText, 210, 29, 11.5, statusColor, .bold, .center, 270)
        drawText(leftLabel, 24, 258, 8.2, cMuted, .medium, .center, 152)
        drawText(centerFooter, 196, 266, 8.2, cMuted, .medium, .center, 310)
        drawText(rightLabel, 514, 62, 8.8, cPhosphor, .semibold, .left, 90)

        NSGraphicsContext.restoreGraphicsState()
    }
}

// MARK: - Variant 1: BIO-CONTAINMENT PLASMA INCINERATOR (UNIT // LOCKBAY-07)

func anomalyField(_ qx: Float, _ qy: Float, _ t: Float) -> Float {
    let a = atan2(qy, qx)
    let r = sqrt(qx * qx + qy * qy)
    let wave = 9.0 * sin(a * 5.0 + t * 2.4) + 6.0 * cos(a * 9.0 - t * 3.7) + 4.0 * sin(a * 13.0 + t * 5.1)
    let body = r - (34.0 + wave * smoothstep(8.0, 42.0, r))
    let sp1 = sqrt(pow(qx - cos(t * 1.3) * 40.0, 2) + pow(qy - sin(t * 1.7) * 28.0, 2)) - 9.5
    let sp2 = sqrt(pow(qx - cos(t * 1.1 + 2.2) * 38.0, 2) + pow(qy - sin(t * 1.9 + 1.0) * 30.0, 2)) - 8.5
    return min(body, min(sp1, sp2))
}

func renderPlasmaSweep(outDir: String) throws {
    try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
    let blips: [(Float, Float)] = [(-22, -16), (26, -12), (10, 24), (-30, 20), (6, -32)]

    for f in 0..<FRAMES {
        let u = Float(f) / Float(FRAMES - 1)
        let t = u * 2.6
        let burnU = smoothstep(0.10, 0.84, u)
        let burnOn: Float = (u > 0.08 && u < 0.86) ? 1.0 : 0.0
        let sterile = smoothstep(0.84, 0.96, u)

        var pixels = [UInt8](repeating: 0, count: W * H * 4)
        for y in 0..<H {
            let scan: Float = (y % 3 == 0) ? 0.87 : 1.0
            for x in 0..<W {
                let px = Float(x), py = Float(y)
                let bayer = bayerAt(x, y)
                var col = drawCommonFrame(x, y, bayer, f, sterile)

                // Left instrument: M314 Motion Tracker / Radar Scope (center 98, 174, r = 56)
                let rx = px - 98, ry = py - 174
                let rr = sqrt(rx * rx + ry * ry)
                if rr <= 58 {
                    let ring = min(abs(rr - 54), min(abs(rr - 36), abs(rr - 18)))
                    if ring < 1.0 && 0.72 > bayer { col = mix(col, sterile > 0.5 ? inkG : inkM, 0.85) }
                    if (abs(rx) < 0.8 || abs(ry) < 0.8) && rr < 54 && 0.35 > bayer { col = mix(col, inkM, 0.55) }
                    let rAng = atan2(ry, rx)
                    let sweepAng = (t * 0.85 - floor(t * 0.85)) * 6.2831853 - 3.1415926
                    var da = (sweepAng - rAng) / 6.2831853
                    da = da - floor(da)
                    if rr < 53 && da < 0.24 {
                        let trail = 1.0 - da / 0.24
                        if trail * trail * 0.55 > bayer {
                            col = mix(col, sterile > 0.5 ? inkG : (burnOn > 0.1 ? inkR : inkA), 0.78)
                        }
                    }
                    for (bi, b) in blips.enumerated() {
                        let alive = 1.0 - smoothstep(Float(bi) * 0.15 + 0.08, Float(bi) * 0.15 + 0.26, burnU)
                        if alive > 0.02 {
                            let bd = sqrt(pow(rx - b.0, 2) + pow(ry - b.1, 2))
                            if bd < 3.5 { col = mix(col, inkR, alive) }
                            else if abs(bd - 6.0) < 0.9 { col = mix(col, inkR, alive * 0.45) }
                        }
                    }
                }

                // Centerpiece: Containment & Incineration Chamber (center 350, 152)
                let cx = px - 350, cy = py - 152
                let dOut = sdChamfer(cx, cy, 146, 88, 22)
                let dIn = sdChamfer(cx, cy, 124, 68, 16)
                if dOut <= 1.2 {
                    if dIn > 0 {
                        let wallT = clamp(dIn / 22.0, 0, 1)
                        var lit = clamp(0.68 - (cx / 146) * 0.16 - (cy / 88) * 0.22, 0.14, 0.94)
                        if wallT < 0.16 || wallT > 0.84 { lit = 0.95 }
                        else if wallT > 0.40 && wallT < 0.60 { lit *= 0.40 }
                        if abs(cx) < 88 && abs(abs(cy) - 78) < 5 {
                            let chev = (cx + cy) * 0.11 - floor((cx + cy) * 0.11)
                            if chev > 0.5 && 0.85 > bayer {
                                col = mix(col, sterile > 0.5 ? inkG : inkA, 1.0)
                            }
                        } else if lit > bayer {
                            col = mix(col, inkP, 1.0)
                        }
                    } else {
                        // Subtle grid
                        let gx = abs((cx / 18.0) - round(cx / 18.0))
                        let gy = abs((cy / 18.0) - round(cy / 18.0))
                        if (gx < 0.04 || gy < 0.04) && 0.28 > bayer { col = mix(col, inkM, 0.35) }

                        let beamY = 66.0 * (1.0 - burnU) + 1.5
                        let inZone = smoothstep(beamY - 6.0, beamY + 6.0, abs(cy))
                        let anomD = anomalyField(cx, cy, t)
                        let aliveMask = (1.0 - smoothstep(0.68, 0.94, burnU)) * (1.0 - inZone * burnOn * 0.92)
                        if anomD < 5.0 * (1.0 - burnU * 0.9) && aliveMask > 0.02 {
                            let shade = clamp((-anomD) / 24.0, 0, 1)
                            let veins: Float = 0.5 + 0.5 * sin(cx * 0.25 + sin(cy * 0.22 + t * 2.5) * 2.0)
                            let tone = clamp((0.28 + 0.72 * shade) * (0.65 + 0.35 * veins), 0, 1)
                            if tone * aliveMask > bayer {
                                let hot = smoothstep(-4.0, 3.0, anomD) * burnOn
                                col = mix(col, mix(inkR, inkP, hot * 0.85), 1.0)
                            }
                        }
                        // Twin plasma sterilization rails
                        if burnOn > 0.5 {
                            let dyBeam = abs(abs(cy) - beamY)
                            if dyBeam < 9.0 {
                                let glow = exp(-dyBeam * 0.45)
                                let core = exp(-dyBeam * 1.6)
                                col = mix(col, mix(inkR, inkP, core), glow * 0.95)
                            }
                        }
                        // Sterile emerald scan verification
                        if sterile > 0.1 {
                            let ringD = abs(sqrt(cx * cx + cy * cy) - 34.0 * sterile)
                            if ringD < 2.2 && 0.8 > bayer { col = mix(col, inkG, sterile * 0.9) }
                        }
                    }
                }

                // Right load gauge
                if px >= 514 && px <= 598 && py >= 82 && py <= 230 {
                    let row = Int((py - 82) / 16)
                    let rowY = (py - 82) - Float(row) * 16
                    if row >= 0 && row < 9 && rowY >= 2 && rowY <= 10 {
                        let baseFill = 0.42 + 0.48 * hashU32(UInt32(row * 29 + 3))
                        let rem = baseFill * (1.0 - burnU * 0.85)
                        let barT = (px - 514) / 84.0
                        if barT <= max(rem, sterile * 0.16) {
                            if 0.82 > bayer { col = mix(col, sterile > 0.5 ? inkG : (burnOn > 0.5 ? inkR : inkP), 0.95) }
                        } else if 0.14 > bayer {
                            col = mix(col, inkM, 0.4)
                        }
                    }
                }

                let vx = (px - 320) / 360, vy = (py - 148) / 190
                let vig = clamp(1.0 - (vx * vx + vy * vy) * 0.25, 0.58, 1.0)
                col *= scan * vig

                let idx = (y * W + x) * 4
                pixels[idx + 0] = UInt8(clamp(col.x, 0, 1) * 255)
                pixels[idx + 1] = UInt8(clamp(col.y, 0, 1) * 255)
                pixels[idx + 2] = UInt8(clamp(col.z, 0, 1) * 255)
                pixels[idx + 3] = 255
            }
        }

        let (stText, stCol): (String, NSColor) = {
            if sterile > 0.5 { return ("STATUS: CHAMBER STERILE", NSColor(srgbRed: 0.345, green: 0.800, blue: 0.557, alpha: 1)) }
            else if burnOn > 0.5 { return ("STATUS: PURGE INCINERATING", NSColor(srgbRed: 0.933, green: 0.329, blue: 0.376, alpha: 1)) }
            else { return ("STATUS: ANOMALY DETECTED", NSColor(srgbRed: 0.933, green: 0.329, blue: 0.376, alpha: 1)) }
        }()
        let outPath = String(format: "%@/frame_%02d.png", outDir, f)
        try finalizeAndSave(
            pixels: &pixels,
            outPath: outPath,
            unitLabel: "UNIT // LOCKBAY-07",
            subLabel: "LOCAL CONTAINMENT NODE",
            statusText: stText,
            statusColor: stCol,
            leftLabel: "TRACKER // 0M-12M",
            centerFooter: "BAY-04 // CACHES · TRACKERS · ROGUE BINARIES",
            rightLabel: "LOAD"
        )
    }
}

// MARK: - Variant 2: AIRLOCK VENT & DECOMPRESSION EJECT (UNIT // LOCKBAY-08)

func renderAirlock(outDir: String) throws {
    try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
    let debrisSeeds: [(Float, Float, Float, Float, Float)] = [
        (-48, -32, 11, 8, 0.05),
        (-12,  26, 13, 9, 0.12),
        ( 34, -22, 10, 10, 0.18),
        (-56,  14,  9, 7, 0.24),
        ( 18,  34, 12, 8, 0.30),
        ( 52,  -4, 10, 9, 0.36),
        (-22, -44,  8, 8, 0.42),
        (  6,   4, 14, 10, 0.48),
    ]

    for f in 0..<FRAMES {
        let u = Float(f) / Float(FRAMES - 1)
        let doorOpen = smoothstep(0.06, 0.32, u) * (1.0 - smoothstep(0.72, 0.88, u))
        let ventU = smoothstep(0.16, 0.78, u)
        let sterile = smoothstep(0.84, 0.96, u)
        let isVacuum = doorOpen > 0.2

        var pixels = [UInt8](repeating: 0, count: W * H * 4)
        for y in 0..<H {
            let scan: Float = (y % 3 == 0) ? 0.87 : 1.0
            for x in 0..<W {
                let px = Float(x), py = Float(y)
                let bayer = bayerAt(x, y)
                var col = drawCommonFrame(x, y, bayer, f, sterile)

                let dx = px - 98, dy = py - 174
                let dr = sqrt(dx * dx + dy * dy)
                if dr <= 58 {
                    let ring = min(abs(dr - 54), min(abs(dr - 38), abs(dr - 18)))
                    if ring < 1.1 && 0.75 > bayer {
                        col = mix(col, sterile > 0.5 ? inkG : (isVacuum ? inkC : inkM), 0.9)
                    }
                    let ang = atan2(dy, dx)
                    let tick = abs(sin(ang * 12.0))
                    if dr > 46 && dr < 53 && tick > 0.96 { col = mix(col, inkP, 0.8) }
                    let pLevel = clamp(1.0 - smoothstep(0.12, 0.66, u) + smoothstep(0.82, 0.98, u), 0, 1)
                    let needleAng = -2.2 + pLevel * 4.4
                    let nx = cos(needleAng), ny = sin(needleAng)
                    let proj = dx * nx + dy * ny
                    let perp = abs(dx * (-ny) + dy * nx)
                    if proj > 0 && proj < 46 && perp < 1.5 {
                        col = mix(col, sterile > 0.5 ? inkG : (pLevel < 0.3 ? inkR : inkA), 0.95)
                    }
                    if dr < 4.5 { col = mix(col, inkP, 0.95) }
                }

                let cx = px - 350, cy = py - 152
                let dOut = sdChamfer(cx, cy, 146, 88, 22)
                let dIn = sdChamfer(cx, cy, 124, 68, 16)
                if dOut <= 1.2 {
                    if dIn > 0 {
                        let wallT = clamp(dIn / 22.0, 0, 1)
                        var lit = clamp(0.68 - (cx / 146) * 0.16 - (cy / 88) * 0.22, 0.14, 0.94)
                        if wallT < 0.16 || wallT > 0.84 { lit = 0.95 }
                        else if wallT > 0.40 && wallT < 0.60 { lit *= 0.40 }
                        if abs(cy) < 42 && abs(abs(cx) - 135) < 6 {
                            let chev = (cx + cy) * 0.12 - floor((cx + cy) * 0.12)
                            if chev > 0.5 && 0.85 > bayer {
                                col = mix(col, sterile > 0.5 ? inkG : (isVacuum ? inkA : inkM), 1.0)
                            }
                        } else if lit > bayer {
                            col = mix(col, inkP, 1.0)
                        }
                    } else {
                        let rowId = Int((cy + 80) / 5.0)
                        let streakPhase = hashU32(UInt32(rowId &* 7919 &+ 13))
                        let speed = 140.0 + streakPhase * 220.0
                        let sx = cx - (ventU * speed + Float(f) * 8.0)
                        let wrapX = sx - floor((sx + 140) / 280) * 280 - 140
                        if isVacuum && abs(wrapX) < (14.0 + doorOpen * 26.0) && (abs(Int(cy + 80) % 5) == 0) {
                            if (0.45 * doorOpen) > bayer { col = mix(col, inkC, 0.72) }
                        }

                        for (bi, seed) in debrisSeeds.enumerated() {
                            let localT = clamp((ventU - seed.4 * 0.45) / 0.55, 0, 1)
                            let ease = localT * localT * localT
                            let bx = seed.0 + ease * 195.0
                            let by = seed.1 * (1.0 - ease * 0.45) + sin(Float(f) * 0.7 + Float(bi)) * 3.0 * doorOpen
                            let shrink = 1.0 - ease * 0.55
                            let bd = sdRBox(cx - bx, cy - by, seed.2 * shrink, seed.3 * shrink, 2.0)
                            if bd < 0 && ease < 0.98 {
                                let tone: Float = 0.85 - abs(bd) * 0.02
                                if tone > bayer { col = mix(col, mix(inkR, inkA, ease * 0.5), 1.0) }
                            } else if bd < 2.2 && bd >= 0 && ease < 0.95 {
                                col = mix(col, inkP, 0.7)
                            }
                        }

                        let gapHalf = doorOpen * 124.0
                        if abs(cx) >= gapHalf {
                            let doorEdge = abs(cx) - gapHalf
                            let rib = (abs(cy) / 14.0) - floor(abs(cy) / 14.0)
                            var dTone: Float = (rib < 0.16) ? 0.22 : 0.52
                            if doorEdge < 5.0 { dTone = 0.94 }
                            else if doorEdge < 10.0 { dTone = 0.20 }
                            if dTone > bayer {
                                let dc = (doorEdge < 5.0) ? (sterile > 0.5 ? inkG : inkA) : inkP
                                col = mix(col, dc, 0.92)
                            } else {
                                col = SIMD3<Float>(0.03, 0.04, 0.038)
                            }
                        }

                        if sterile > 0.1 && abs(cx) < 2.5 {
                            col = mix(col, inkG, exp(-abs(cx) * 0.8) * sterile)
                        }
                    }
                }

                if px >= 514 && px <= 598 && py >= 82 && py <= 230 {
                    let row = Int((py - 82) / 16)
                    let rowY = (py - 82) - Float(row) * 16
                    if row >= 0 && row < 9 && rowY >= 2 && rowY <= 10 {
                        let baseFill = 0.45 + 0.45 * hashU32(UInt32(row * 31 + 7))
                        let remFill = baseFill * (1.0 - smoothstep(Float(row) * 0.07, Float(row) * 0.07 + 0.35, ventU))
                        let barT = (px - 514) / 84.0
                        if barT <= max(remFill, sterile * 0.14) {
                            if 0.82 > bayer { col = mix(col, sterile > 0.5 ? inkG : (isVacuum ? inkC : inkR), 0.95) }
                        } else if 0.14 > bayer {
                            col = mix(col, inkM, 0.45)
                        }
                    }
                }

                let vx = (px - 320) / 360, vy = (py - 148) / 190
                let vig = clamp(1.0 - (vx * vx + vy * vy) * 0.25, 0.58, 1.0)
                col *= scan * vig

                let idx = (y * W + x) * 4
                pixels[idx + 0] = UInt8(clamp(col.x, 0, 1) * 255)
                pixels[idx + 1] = UInt8(clamp(col.y, 0, 1) * 255)
                pixels[idx + 2] = UInt8(clamp(col.z, 0, 1) * 255)
                pixels[idx + 3] = 255
            }
        }

        let (stText, stCol): (String, NSColor) = {
            if sterile > 0.5 { return ("STATUS: AIRLOCK SEALED", NSColor(srgbRed: 0.345, green: 0.800, blue: 0.557, alpha: 1)) }
            else if isVacuum { return ("STATUS: VENTING DEBRIS", NSColor(srgbRed: 0.420, green: 0.760, blue: 0.920, alpha: 1)) }
            else { return ("STATUS: CYCLING AIRLOCK", NSColor(srgbRed: 0.933, green: 0.329, blue: 0.376, alpha: 1)) }
        }()
        let kpa = Int(round(clamp(101.0 * (1.0 - smoothstep(0.12, 0.66, u) + smoothstep(0.82, 0.98, u)), 0, 101)))
        let outPath = String(format: "%@/frame_%02d.png", outDir, f)
        try finalizeAndSave(
            pixels: &pixels,
            outPath: outPath,
            unitLabel: "UNIT // LOCKBAY-08",
            subLabel: "VACUUM EJECTION LOCK",
            statusText: stText,
            statusColor: stCol,
            leftLabel: String(format: "PRESSURE // %03d KPA", kpa),
            centerFooter: "LOCK-02 // UNUSED APPS · JUNK · TRACKERS",
            rightLabel: "DEBRIS"
        )
    }
}

// MARK: - Variant 3: SECTOR SHRED & PLATTER LASER WIPE (UNIT // LOCKBAY-09)

func renderShred(outDir: String) throws {
    try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

    for f in 0..<FRAMES {
        let u = Float(f) / Float(FRAMES - 1)
        let sweepU = smoothstep(0.08, 0.82, u)
        let sterile = smoothstep(0.82, 0.96, u)
        let laserX = -114.0 + sweepU * 228.0
        let laserActive: Float = (u > 0.06 && u < 0.85) ? 1.0 : 0.0

        var pixels = [UInt8](repeating: 0, count: W * H * 4)
        for y in 0..<H {
            let scan: Float = (y % 3 == 0) ? 0.87 : 1.0
            for x in 0..<W {
                let px = Float(x), py = Float(y)
                let bayer = bayerAt(x, y)
                var col = drawCommonFrame(x, y, bayer, f, sterile)

                let dx = px - 98, dy = py - 174
                let dr = sqrt(dx * dx + dy * dy)
                if dr <= 58 {
                    let ring = min(abs(dr - 54), min(abs(dr - 42), min(abs(dr - 30), abs(dr - 16))))
                    if ring < 1.0 && 0.72 > bayer { col = mix(col, sterile > 0.5 ? inkG : inkM, 0.85) }
                    if dr > 17 && dr < 53 {
                        let ang = atan2(dy, dx) + Float(f) * 0.22
                        let sector = Int(floor((ang + 6.2831853 * 4.0) / 0.523598)) % 12
                        let track = Int((dr - 17) / 12)
                        let dirty = hashU32(UInt32(sector * 37 + track * 101 + 5)) > 0.42
                        let wipeOrder = Float(sector) / 12.0 * 0.75 + Float(track) * 0.08
                        let wiped = sweepU > wipeOrder
                        if dirty && 0.65 > bayer {
                            col = mix(col, wiped ? inkG : inkR, wiped ? 0.55 : 0.88)
                        }
                    }
                    if dr < 10 && dr > 5 && 0.85 > bayer { col = mix(col, inkP, 0.9) }
                    let armAng = -0.6 + sweepU * 0.9
                    let ax = cos(armAng), ay = sin(armAng)
                    let proj = (px - 146) * (-ax) + (py - 216) * (-ay)
                    let perp = abs((px - 146) * ay - (py - 216) * ax)
                    if proj > 0 && proj < 62 && perp < 1.8 { col = mix(col, inkP, 0.9) }
                }

                let cx = px - 350, cy = py - 152
                let dOut = sdChamfer(cx, cy, 146, 88, 22)
                let dIn = sdChamfer(cx, cy, 124, 68, 16)
                if dOut <= 1.2 {
                    if dIn > 0 {
                        let wallT = clamp(dIn / 22.0, 0, 1)
                        var lit = clamp(0.68 - (cx / 146) * 0.16 - (cy / 88) * 0.22, 0.14, 0.94)
                        if wallT < 0.16 || wallT > 0.84 { lit = 0.95 }
                        else if wallT > 0.40 && wallT < 0.60 { lit *= 0.40 }
                        if abs(cx) < 92 && abs(abs(cy) - 78) < 5 {
                            let chev = (cx - cy) * 0.11 - floor((cx - cy) * 0.11)
                            if chev > 0.5 && 0.85 > bayer { col = mix(col, sterile > 0.5 ? inkG : inkA, 1.0) }
                        } else if lit > bayer { col = mix(col, inkP, 1.0) }
                    } else {
                        let cols = 12, rows = 6
                        let cellW: Float = 224.0 / Float(cols)
                        let cellH: Float = 114.0 / Float(rows)
                        let gx = cx + 112.0, gy = cy + 57.0
                        let ci = Int(floor(gx / cellW)), ri = Int(floor(gy / cellH))
                        if ci >= 0 && ci < cols && ri >= 0 && ri < rows {
                            let lx = gx - (Float(ci) + 0.5) * cellW
                            let ly = gy - (Float(ri) + 0.5) * cellH
                            let cellCenterX = -112.0 + (Float(ci) + 0.5) * cellW
                            let isJunk = hashU32(UInt32(ci * 53 + ri * 97 + 19)) > 0.36
                            let passed = cellCenterX < laserX
                            let nearBeam = abs(cellCenterX - laserX) < 14.0 && laserActive > 0.5
                            let bd = sdRBox(lx, ly, cellW * 0.38, cellH * 0.36, 1.5)
                            if bd < 0 {
                                if nearBeam && isJunk {
                                    col = mix(col, inkP, 0.96)
                                } else if passed {
                                    let t: Float = isJunk ? 0.42 : 0.18
                                    if t > bayer { col = mix(col, sterile > 0.5 ? inkG : inkM, isJunk ? 0.85 : 0.45) }
                                } else if isJunk {
                                    let pulse = 0.72 + 0.22 * sin(Float(f) * 0.6 + Float(ci + ri))
                                    if pulse > bayer { col = mix(col, inkR, 0.95) }
                                } else if 0.16 > bayer {
                                    col = mix(col, inkM, 0.4)
                                }
                            }
                        }

                        if laserActive > 0.5 {
                            let distL = abs(cx - laserX)
                            if distL < 12.0 {
                                col = mix(col, mix(inkA, inkP, exp(-distL * 1.6)), exp(-distL * 0.42) * 0.95)
                            }
                            let sparkHash = hashU32(UInt32(x &* 3571 &+ y &* 6199 &+ f &* 1301))
                            if cx < laserX && cx > laserX - 28.0 && sparkHash > 0.975 { col = mix(col, inkA, 0.95) }
                        }
                    }
                }

                if px >= 514 && px <= 598 && py >= 82 && py <= 230 {
                    let row = Int((py - 82) / 16)
                    let rowY = (py - 82) - Float(row) * 16
                    if row >= 0 && row < 9 && rowY >= 2 && rowY <= 10 {
                        let invRow = 8 - row
                        let threshold = Float(invRow) / 9.0
                        let litRow = sweepU >= threshold
                        let barT = (px - 514) / 84.0
                        let fillW: Float = litRow ? (0.65 + 0.30 * hashU32(UInt32(row * 17 + 3))) : 0.12
                        if barT <= fillW {
                            if 0.82 > bayer { col = mix(col, litRow ? inkG : inkM, litRow ? 0.95 : 0.45) }
                        } else if 0.14 > bayer { col = mix(col, inkM, 0.35) }
                    }
                }

                let vx = (px - 320) / 360, vy = (py - 148) / 190
                let vig = clamp(1.0 - (vx * vx + vy * vy) * 0.25, 0.58, 1.0)
                col *= scan * vig

                let idx = (y * W + x) * 4
                pixels[idx + 0] = UInt8(clamp(col.x, 0, 1) * 255)
                pixels[idx + 1] = UInt8(clamp(col.y, 0, 1) * 255)
                pixels[idx + 2] = UInt8(clamp(col.z, 0, 1) * 255)
                pixels[idx + 3] = 255
            }
        }

        let pct = Int(round(sweepU * 100.0))
        let (stText, stCol): (String, NSColor) = {
            if sterile > 0.5 { return ("STATUS: SECTORS ZEROED", NSColor(srgbRed: 0.345, green: 0.800, blue: 0.557, alpha: 1)) }
            else { return ("STATUS: LASER COMPACTING", NSColor(srgbRed: 0.886, green: 0.698, blue: 0.361, alpha: 1)) }
        }()
        let outPath = String(format: "%@/frame_%02d.png", outDir, f)
        try finalizeAndSave(
            pixels: &pixels,
            outPath: outPath,
            unitLabel: "UNIT // LOCKBAY-09",
            subLabel: "SECTOR COMPACTOR",
            statusText: stText,
            statusColor: stCol,
            leftLabel: String(format: "RECLAIMED // %03d%%", pct),
            centerFooter: "ARRAY-07 // BLOCKS · CACHES · ARTIFACTS",
            rightLabel: "CLEAN"
        )
    }
}

// MARK: - Overview 24-frame Metallic Lockbay Airlock Relief Emblem (192x192)

func renderLockbayRelief(outDir: String) throws {
    try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
    let RW = 192, RH = 192
    for f in 0..<FRAMES {
        let u = Float(f) / Float(FRAMES - 1)
        // Doors slide smoothly closed -> emerald lock engages -> subtle specular sweep across brushed titanium!
        let openGap = (1.0 - smoothstep(0.05, 0.55, u)) * 22.0
        let lockPulse = smoothstep(0.50, 0.78, u)
        let sheenX = -120.0 + u * 240.0

        var pixels = [UInt8](repeating: 0, count: RW * RH * 4)
        for y in 0..<RH {
            for x in 0..<RW {
                let cx = Float(x) - 96.0
                let cy = Float(y) - 96.0
                var col = SIMD3<Float>(0.095, 0.098, 0.106)
                var alpha: Float = 0.0

                let dOuter = sdChamfer(cx, cy, 78, 72, 22)
                let dInner = sdChamfer(cx, cy, 56, 50, 15)
                let sheen = exp(-pow((cx + cy * 0.5 - sheenX) / 28.0, 2)) * 0.24

                if dOuter <= 0 {
                    alpha = clamp(-dOuter * 1.2, 0, 1)
                    if dInner > 0 {
                        // Brushed matte titanium-graphite outer octagonal bulkhead
                        let bevel = clamp((dInner / 22.0), 0, 1)
                        let dirLight = clamp(0.42 - cx * 0.0022 - cy * 0.0032, 0.14, 0.72)
                        let rim: Float = (bevel < 0.12 || bevel > 0.88) ? 0.18 : 0.0
                        let groove: Float = (bevel > 0.44 && bevel < 0.56) ? -0.14 : 0.0
                        let l = clamp(dirLight + rim + groove + sheen, 0.08, 0.94)
                        col = SIMD3<Float>(l * 0.92, l * 0.94, l * 0.98)

                        // Corner bolts
                        let bolts: [(Float, Float)] = [(-54, -48), (54, -48), (-54, 48), (54, 48)]
                        for (bx, by) in bolts {
                            let bd = sqrt(pow(cx - bx, 2) + pow(cy - by, 2))
                            if bd < 5.0 { col *= (bd < 2.6 ? 0.35 : 0.75) }
                        }
                    } else {
                        // Interior recessed chamber + twin closing armored lock doors
                        col = SIMD3<Float>(0.045, 0.050, 0.055)
                        if abs(cx) >= openGap {
                            let edge = abs(cx) - openGap
                            let rib: Float = (abs(Int(cy + 100) % 12) < 2) ? -0.08 : 0.0
                            let baseL = clamp(0.32 - cy * 0.002 + rib + sheen * 0.7, 0.12, 0.80)
                            col = SIMD3<Float>(baseL * 0.92, baseL * 0.95, baseL * 1.0)
                            if edge < 4.5 {
                                col = SIMD3<Float>(0.76, 0.80, 0.84)
                            }
                        }
                        // Central phosphor-emerald vertical lock seal glow!
                        let seamD = abs(cx)
                        if seamD < 14.0 && abs(cy) < 42.0 {
                            let core = exp(-seamD * 0.65) * (0.25 + 0.75 * lockPulse)
                            let halo = exp(-seamD * 0.18) * 0.30 * lockPulse
                            col = mix(col, inkG, clamp(core + halo, 0, 1))
                        }
                    }
                }

                let idx = (y * RW + x) * 4
                pixels[idx + 0] = UInt8(clamp(col.x, 0, 1) * alpha * 255)
                pixels[idx + 1] = UInt8(clamp(col.y, 0, 1) * alpha * 255)
                pixels[idx + 2] = UInt8(clamp(col.z, 0, 1) * alpha * 255)
                pixels[idx + 3] = UInt8(clamp(alpha, 0, 1) * 255)
            }
        }
        let outPath = String(format: "%@/frame_%02d.png", outDir, f)
        try savePNG(pixels: &pixels, width: RW, height: RH, outPath: outPath)
    }
}

let root = FileManager.default.currentDirectoryPath
try renderPlasmaSweep(outDir: "\(root)/Resources/Assets/purge_sweep")
try renderAirlock(outDir: "\(root)/Resources/Assets/purge_airlock")
try renderShred(outDir: "\(root)/Resources/Assets/purge_shred")
try renderLockbayRelief(outDir: "\(root)/Resources/Assets/lockbay_relief")
print("Rendered all 3 Lockbay removal animations + 24-frame Lockbay relief emblem!")
