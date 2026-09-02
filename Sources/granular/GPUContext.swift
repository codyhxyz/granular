import Foundation
import Metal

/// Device, queue, and the shader library.
///
/// The library comes from `grMetallibBase64`, a Swift file generated at build
/// time by GranularMetalPlugin from the output of `xcrun metal`. Embedding it
/// means there is no bundle lookup, no working-directory dependence, and no
/// runtime shader compilation -- a shader error is a `swift build` error.
final class GPUContext {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let library: MTLLibrary

    init() throws {
        guard let dev = MTLCreateSystemDefaultDevice() else {
            throw GRError("no Metal device available")
        }
        guard let q = dev.makeCommandQueue() else {
            throw GRError("could not create a command queue")
        }
        device = dev
        queue = q

        guard let raw = Data(base64Encoded: grMetallibBase64) else {
            throw GRError("embedded metallib is not valid base64 -- the build plugin misfired")
        }
        let dd = raw.withUnsafeBytes { DispatchData(bytes: $0) }
        library = try dev.makeLibrary(data: dd as __DispatchData)
    }

    func function(_ name: String) throws -> MTLFunction {
        guard let f = library.makeFunction(name: name) else {
            throw GRError("kernel entry point '\(name)' not found in the metallib. "
                        + "Available: \(library.functionNames.sorted().joined(separator: ", "))")
        }
        return f
    }

    /// Builds a pipeline, setting `threadGroupSizeIsMultipleOfThreadExecutionWidth`
    /// only when it is genuinely true for the shape we will dispatch. Claiming it
    /// falsely is undefined behaviour, and the win is a per-lane bounds check.
    func pipeline(_ name: String,
                  threadgroup tg: MTLSize,
                  threads: MTLSize) throws -> (state: MTLComputePipelineState, exact: Bool) {
        let fn = try function(name)

        // First build a plain pipeline just to learn threadExecutionWidth.
        let probe = try device.makeComputePipelineState(function: fn)
        let execWidth = probe.threadExecutionWidth

        let tgTotal = tg.width * tg.height * tg.depth
        let dividesGrid = threads.width % tg.width == 0
                       && threads.height % tg.height == 0
                       && threads.depth % tg.depth == 0
        let exact = (tgTotal % execWidth == 0) && dividesGrid

        guard tgTotal <= probe.maxTotalThreadsPerThreadgroup else {
            throw GRError("threadgroup \(tg.width)x\(tg.height) = \(tgTotal) threads exceeds "
                        + "maxTotalThreadsPerThreadgroup (\(probe.maxTotalThreadsPerThreadgroup)) "
                        + "for '\(name)'")
        }

        guard exact else { return (probe, false) }

        let desc = MTLComputePipelineDescriptor()
        desc.computeFunction = fn
        desc.threadGroupSizeIsMultipleOfThreadExecutionWidth = true
        let state = try device.makeComputePipelineState(descriptor: desc,
                                                        options: [],
                                                        reflection: nil)
        return (state, true)
    }
}

struct GRError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}
