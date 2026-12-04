// DemoFrames — renders the agent-lume aura offscreen so the README and site can
// showcase every preset and v1.5.0 shape (bezel, notch, window, pointer, Light
// Mode, Touch ID greenlight) directly from the shipped Metal shader.
//
// Build:  swiftc -O Tools/DemoFrames/main.swift -framework Metal -framework CoreGraphics -framework ImageIO -o /tmp/demo-frames
// Run:    /tmp/demo-frames --repo . --presets presets.json --out assets/frames

import Foundation
import Metal
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Named DemoPreset so the offscreen tool can be typechecked in the same
// compilation unit as AgentLumeCore, which owns the public `Preset` model.
struct DemoPreset: Decodable {
    let slug: String
    let name: String
    let subtitle: String
    let colors: [String]
    let duration: Double
    let shape: String?        // "bezel" (default), "notch", "pointer", "window"
    let lightMode: Bool?      // default false
    let motionStyle: Int32?   // optional explicit override
    let greenlight: Bool?     // true -> approval morphing into SIGUSR1 emerald wave
    let renderWidth: Int?     // optional override for tight notch / window surfaces
    let renderHeight: Int?    // optional override for tight notch / window surfaces
    let scale: Float?         // backing scale for notch / pointer modes
}

// Matches CausticUniforms in MetalAura.swift: 192 bytes, 16-byte aligned
// (64-byte prologue + eight float4 palette slots).
struct Uniforms {
    var resolution: SIMD2<Float>
    var time: Float
    var duration: Float
    var colorCount: Int32
    var reduceMotion: Int32
    var edrHeadroom: Float
    var cornerRadius: Float
    var notchRect: SIMD4<Float>
    var motionStyle: Int32
    var lightMode: Int32
    var greenlightTime: Float
    var notchScale: Float
    var c0: SIMD4<Float>
    var c1: SIMD4<Float>
    var c2: SIMD4<Float>
    var c3: SIMD4<Float>
    var c4: SIMD4<Float>
    var c5: SIMD4<Float>
    var c6: SIMD4<Float>
    var c7: SIMD4<Float>
}

func defaultMotionStyle(for slug: String) -> Int32 {
    switch slug {
    case "approval", "greenlight": return 1
    case "error": return 2
    default: return 0
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("demo-frames: \(message)\n".utf8))
    exit(1)
}

func parseHex(_ raw: String) -> SIMD4<Float> {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.hasPrefix("#") { s.removeFirst() }
    guard s.count == 6, let value = UInt32(s, radix: 16) else { fail("bad hex \(raw)") }
    return SIMD4<Float>(
        Float((value >> 16) & 0xFF) / 255,
        Float((value >> 8) & 0xFF) / 255,
        Float(value & 0xFF) / 255,
        1
    )
}

func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
    let t = max(0.0, min(1.0, (x - edge0) / max(edge1 - edge0, 1e-4)))
    return t * t * (3.0 - 2.0 * t)
}

/// Exact matching greenlight palette from MetalAura.swift.
let approvedHexes = [
    "#30D158", "#86EFAC", "#4ADE80", "#BBF7D0",
    "#5AF57A", "#A7F3B8", "#34E865", "#DCFCE7",
]

/// Graceful S-glide for the pointer demo in Y-up pixels relative to screen center.
/// Shared by `Tools/make_assets.py` so the composited macOS cursor arrow lands
/// at the exact same pixel every frame.
func demoPointerOffsetPx(time: Double, duration: Double) -> SIMD2<Float> {
    let p = max(0.0, min(1.0, time / max(duration, 0.1)))
    let x = Float(-220.0 + 440.0 * p)
    let y = Float(sin(p * Double.pi * 2.0) * 80.0)
    return SIMD2<Float>(x, y)
}

// MARK: - Arguments

var repoPath = FileManager.default.currentDirectoryPath
var outPath = "assets/frames"
var width = 1920
var height = 1080
var fps = 30
var only: String? = nil
var presetsPath: String? = nil
var stills = false
var notchWidth: Float = 0
var notchHeight: Float = 0
var notchRadius: Float = 0
var cornerRadius: Float = 0

var args = Array(CommandLine.arguments.dropFirst())
var index = 0
while index < args.count {
    let flag = args[index]
    func next() -> String {
        index += 1
        guard index < args.count else { fail("missing value for \(flag)") }
        return args[index]
    }
    switch flag {
    case "--repo": repoPath = next()
    case "--out": outPath = next()
    case "--width": width = Int(next()) ?? width
    case "--height": height = Int(next()) ?? height
    case "--fps": fps = Int(next()) ?? fps
    case "--only": only = next()
    case "--presets": presetsPath = next()
    case "--stills": stills = true
    case "--notch-width": notchWidth = Float(next()) ?? notchWidth
    case "--notch-height": notchHeight = Float(next()) ?? notchHeight
    case "--notch-radius": notchRadius = Float(next()) ?? notchRadius
    case "--corner-radius": cornerRadius = Float(next()) ?? cornerRadius
    default: fail("unknown flag \(flag)")
    }
    index += 1
}

guard let presetsPath else { fail("--presets is required") }
let presets: [DemoPreset]
do {
    let data = try Data(contentsOf: URL(fileURLWithPath: presetsPath))
    presets = try JSONDecoder().decode([DemoPreset].self, from: data)
} catch {
    fail("cannot read presets: \(error)")
}

let metalPath = repoPath + "/Sources/AgentLumeCore/MetalAura.swift"
guard let metalSource = try? String(contentsOfFile: metalPath, encoding: .utf8) else {
    fail("cannot read \(metalPath)")
}
guard let start = metalSource.range(of: "causticShaderSource = \"\"\"") else {
    fail("shader marker not found")
}
let tail = metalSource[start.upperBound...]
guard let end = tail.range(of: "\"\"\"") else { fail("shader terminator not found") }
let shaderSource = String(tail[..<end.lowerBound])

// MARK: - Metal setup

guard let device = MTLCreateSystemDefaultDevice() else { fail("no Metal device") }
guard let queue = device.makeCommandQueue() else { fail("no command queue") }

let library: MTLLibrary
do {
    library = try device.makeLibrary(source: shaderSource, options: nil)
} catch {
    fail("shader compile failed: \(error)")
}

guard let vertex = library.makeFunction(name: "causticVertex"),
      let fragment = library.makeFunction(name: "causticFragment") else {
    fail("shader functions missing")
}

let pipelineDescriptor = MTLRenderPipelineDescriptor()
pipelineDescriptor.vertexFunction = vertex
pipelineDescriptor.fragmentFunction = fragment
let attachment = pipelineDescriptor.colorAttachments[0]!
attachment.pixelFormat = .bgra8Unorm
attachment.isBlendingEnabled = true
attachment.rgbBlendOperation = .add
attachment.alphaBlendOperation = .add
attachment.sourceRGBBlendFactor = .one
attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
attachment.sourceAlphaBlendFactor = .one
attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha

let pipeline: MTLRenderPipelineState
do {
    pipeline = try device.makeRenderPipelineState(descriptor: pipelineDescriptor)
} catch {
    fail("pipeline creation failed: \(error)")
}

let colorSpace = CGColorSpaceCreateDeviceRGB()
let bitmapInfo = CGBitmapInfo(rawValue:
    CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)

func makeTexture(w: Int, h: Int) -> MTLTexture {
    let desc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false
    )
    desc.usage = [.renderTarget, .shaderRead]
    desc.storageMode = .shared
    guard let tex = device.makeTexture(descriptor: desc) else { fail("no texture \(w)x\(h)") }
    return tex
}

func writePNG(_ image: CGImage, to url: URL) {
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL, UTType.png.identifier as CFString, 1, nil
    ) else { fail("cannot create PNG destination") }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fail("cannot write \(url.path)") }
}

// MARK: - Render

print("demo-frames: default \(width)x\(height) @ \(fps)fps, uniform stride \(MemoryLayout<Uniforms>.stride)")
if MemoryLayout<Uniforms>.stride != 192 { fail("uniform layout drift") }

let approvedPadded = approvedHexes.map(parseHex)
let fileManager = FileManager.default
let root = URL(fileURLWithPath: outPath, isDirectory: true)
var textureCache: [String: MTLTexture] = [:]

for preset in presets {
    if let only, only != preset.slug { continue }

    let dir = root.appendingPathComponent(preset.slug, isDirectory: true)
    try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)

    let shape = preset.shape ?? "bezel"
    let texW = preset.renderWidth ?? width
    let texH = preset.renderHeight ?? height
    let cacheKey = "\(texW)x\(texH)"
    let texture = textureCache[cacheKey] ?? {
        let t = makeTexture(w: texW, h: texH)
        textureCache[cacheKey] = t
        return t
    }()

    let bytesPerRow = texW * 4
    var pixelBuffer = [UInt8](repeating: 0, count: bytesPerRow * texH)

    let palette = preset.colors.map(parseHex)
    let basePadded = (0..<8).map { palette[$0 % palette.count] }
    let frames = stills ? 1 : Int((preset.duration * Double(fps)).rounded())
    let isLight: Int32 = (preset.lightMode == true) ? 1 : 0
    let isGreenlight = preset.greenlight == true
    let greenTrigger = 0.95

    for frame in 0..<frames {
        let timeDouble = stills ? (preset.duration * 0.48) : (Double(frame) / Double(fps))
        let time = Float(timeDouble)

        var notchVec = SIMD4<Float>(0, notchWidth, notchHeight, notchRadius)
        var notchScaleVal: Float = 0
        var cRadius = cornerRadius
        var styleVal = preset.motionStyle ?? defaultMotionStyle(for: preset.slug)
        var greenTime: Float = -1.0
        var colors = basePadded
        var shaderDuration = Float(preset.duration)

        if shape == "notch" {
            notchScaleVal = preset.scale ?? 1.5
            notchVec = SIMD4<Float>(0, notchWidth, notchHeight, notchRadius)
            cRadius = notchRadius
        } else if shape == "window" {
            notchScaleVal = 0
            notchVec = SIMD4<Float>(0, 0, 0, 0)
            cRadius = 18.0
        } else if shape == "pointer" {
            let ptrScale = preset.scale ?? 1.85
            notchScaleVal = -ptrScale
            let live = demoPointerOffsetPx(time: timeDouble, duration: preset.duration)
            let trail = demoPointerOffsetPx(time: max(0.0, timeDouble - 0.085), duration: preset.duration)
            notchVec = SIMD4<Float>(live.x, live.y, trail.x, trail.y)
            cRadius = 0
        }

        if isGreenlight {
            shaderDuration = Float(preset.duration)
            if timeDouble >= greenTrigger {
                let gElapsed = timeDouble - greenTrigger
                greenTime = Float(gElapsed)
                styleVal = 3
                let mixT = Float(smoothstep(0.0, 0.18, gElapsed))
                colors = (0..<8).map { idx in
                    basePadded[idx] + (approvedPadded[idx] - basePadded[idx]) * mixT
                }
            }
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        guard let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            fail("cannot encode frame")
        }

        var uniforms = Uniforms(
            resolution: SIMD2<Float>(Float(texW), Float(texH)),
            time: time,
            duration: shaderDuration,
            colorCount: Int32(min(palette.count, 8)),
            reduceMotion: 0,
            edrHeadroom: 1.0,
            cornerRadius: cRadius,
            notchRect: notchVec,
            motionStyle: styleVal,
            lightMode: isLight,
            greenlightTime: greenTime,
            notchScale: notchScaleVal,
            c0: colors[0], c1: colors[1], c2: colors[2], c3: colors[3],
            c4: colors[4], c5: colors[5], c6: colors[6], c7: colors[7]
        )

        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        texture.getBytes(
            &pixelBuffer,
            bytesPerRow: bytesPerRow,
            from: MTLRegionMake2D(0, 0, texW, texH),
            mipmapLevel: 0
        )

        let data = Data(pixelBuffer)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(
                width: texW, height: texH,
                bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: colorSpace, bitmapInfo: bitmapInfo,
                provider: provider, decode: nil,
                shouldInterpolate: true, intent: .defaultIntent
              ) else { fail("cannot build CGImage") }

        let file = dir.appendingPathComponent(String(format: "frame_%04d.png", frame))
        writePNG(image, to: file)
    }

    print("  \(preset.slug) (\(shape)): \(frames) frames @ \(texW)x\(texH)")
}

print("done")
