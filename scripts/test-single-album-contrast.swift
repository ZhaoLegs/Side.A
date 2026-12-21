#!/usr/bin/env swift
// Test the cover's actual colour interpolation independently of SwiftUI's layer sampler.
import Foundation
import Metal
import simd

guard let device = MTLCreateSystemDefaultDevice() else { fatalError("Metal device required") }
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let file = try String(contentsOf: root.appendingPathComponent("Side.A/Side.A/Views/CoverWallBlur.metal"), encoding: .utf8)
guard let start = file.range(of: "static inline half3 sleeveHalftoneColor("),
      let end = file.range(of: "\n}", range: start.upperBound..<file.endIndex) else {
    fatalError("Missing halftone colour function")
}
let colors = 4096  // 16 levels per channel, including neutral and saturated colours.
let intervals = 16
let source = """
#include <metal_stdlib>
using namespace metal;
\(file[start.lowerBound..<end.upperBound])

kernel void check(device float3 *out [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    uint i = gid.x;
    half3 ink = half3(i / 256, (i / 16) % 16, i % 16) / 15.0h;
    half coverage = half(gid.y % \(intervals + 1)) / half(\(intervals));
    half gap = gid.y <= \(intervals) ? 0.90h : 0.84h;
    out[gid.y * \(colors) + i] = float3(sleeveHalftoneColor(ink, coverage, gap));
}
"""
let library = try device.makeLibrary(source: source, options: nil)
let pipeline = try device.makeComputePipelineState(function: library.makeFunction(name: "check")!)
typealias RGB = SIMD3<Float>
let count = colors * (intervals + 1) * 2
let output = device.makeBuffer(length: count * MemoryLayout<RGB>.stride, options: .storageModeShared)!
let queue = device.makeCommandQueue()!, command = queue.makeCommandBuffer()!
let encoder = command.makeComputeCommandEncoder()!
encoder.setComputePipelineState(pipeline)
encoder.setBuffer(output, offset: 0, index: 0)
encoder.dispatchThreads(MTLSize(width: colors, height: count / colors, depth: 1),
                        threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth, height: 1, depth: 1))
encoder.endEncoding()
command.commit()
command.waitUntilCompleted()
if let error = command.error { throw error }

let results = output.contents().bindMemory(to: RGB.self, capacity: count)
for i in 0..<colors {
    let ink = RGB(Float(i / 256), Float((i / 16) % 16), Float(i % 16)) / 15
    for (surface, gap) in [Float(0.90), Float(0.84)].enumerated() {
        var previous = RGB.zero
        for step in 0...intervals {
            let row = surface * (intervals + 1) + step
            let actual = results[row * colors + i]
            let expected = ink * (gap + (1 - gap) * Float(step) / Float(intervals))
            precondition(simd_length(actual - expected) < 0.002, "Tint changed at \(ink), step \(step)")
            precondition((actual - previous).min() >= 0, "Coverage darkened \(ink) at step \(step)")
            previous = actual
        }
    }
}
print("PASS: 4096 halftone colours, darker gaps, full-strength dots and monotonic coverage")
