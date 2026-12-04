// DemoFrames — renders the agent-lume aura offscreen so the README can show
// every preset without recording a desktop. The shader is read from
// Sources/AgentLumeCore/MetalAura.swift at runtime, so the demo cannot drift
// from the shipped effect.
//
// Build:  swiftc -O Tools/DemoFrames/main.swift -framework Metal -framework CoreGraphics -framework ImageIO -o /tmp/demo-frames
// Run:    /tmp/demo-frames --repo . --out assets/frames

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

/// The shader's `motionStyle` integer per demo preset: approval and error keep
/// their own choreography, everything else blooms from the notch.
func motionStyle(for slug: String) -> Int32 {
    switch slug {
    case "approval": return 1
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

let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(
    pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
)
textureDescriptor.usage = [.renderTarget, .shaderRead]
textureDescriptor.storageMode = .shared
guard let texture = device.makeTexture(descriptor: textureDescriptor) else { fail("no texture") }

let bytesPerRow = width * 4
var pixelBuffer = [UInt8](repeating: 0, count: bytesPerRow * height)
let colorSpace = CGColorSpaceCreateDeviceRGB()
let bitmapInfo = CGBitmapInfo(rawValue:
    CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)

func writePNG(_ image: CGImage, to url: URL) {
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL, UTType.png.identifier as CFString, 1, nil
    ) else { fail("cannot create PNG destination") }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fail("cannot write \(url.path)") }
}

// MARK: - Render

print("demo-frames: \(width)x\(height) @ \(fps)fps, uniform stride \(MemoryLayout<Uniforms>.stride)")
if MemoryLayout<Uniforms>.stride != 192 { fail("uniform layout drift") }

let fileManager = FileManager.default
let root = URL(fileURLWithPath: outPath, isDirectory: true)

for preset in presets {
    if let only, only != preset.slug { continue }

    let dir = root.appendingPathComponent(preset.slug, isDirectory: true)
    try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)

    let palette = preset.colors.map(parseHex)
    let padded = (0..<8).map { palette[$0 % palette.count] }
    let frames = stills ? 1 : Int((preset.duration * Double(fps)).rounded())

    for frame in 0..<frames {
        let time = stills ? Float(preset.duration * 0.5) : Float(Double(frame) / Double(fps))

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
            resolution: SIMD2<Float>(Float(width), Float(height)),
            time: time,
            duration: Float(preset.duration),
            colorCount: Int32(min(palette.count, 8)),
            reduceMotion: 0,
            // Demo frames stay SDR for PNG/MP4 compositing; optional notch matches MacBook Pro.
            edrHeadroom: 1.0,
            cornerRadius: cornerRadius,
            notchRect: SIMD4<Float>(0, notchWidth, notchHeight, notchRadius),
            motionStyle: motionStyle(for: preset.slug),
            lightMode: 0,
            // -1 disables the Touch ID greenlight morph; demo frames only ever
            // show the entry choreography.
            greenlightTime: -1.0,
            notchScale: 0,
            c0: padded[0], c1: padded[1], c2: padded[2], c3: padded[3],
            c4: padded[4], c5: padded[5], c6: padded[6], c7: padded[7]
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
            from: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0
        )

        let data = Data(pixelBuffer)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(
                width: width, height: height,
                bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: colorSpace, bitmapInfo: bitmapInfo,
                provider: provider, decode: nil,
                shouldInterpolate: true, intent: .defaultIntent
              ) else { fail("cannot build CGImage") }

        let file = dir.appendingPathComponent(String(format: "frame_%04d.png", frame))
        writePNG(image, to: file)
    }

    print("  \(preset.slug): \(frames) frames")
}

print("done")
