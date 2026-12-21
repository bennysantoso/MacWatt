#!/bin/sh
# Hold CPU, RAM and GPU near a chosen share of the whole system.
set -eu
percent=${1:-50}
duration=${2:-1}
usage() { echo "Usage: $0 [percent 50-80] [minutes, or seconds as 30s]   (default: 50 1)" >&2; exit 2; }
case $percent in [5-7][0-9]|80) ;; *) usage ;; esac
case $duration in *s) number=${duration%s} unit=1 ;; *) number=$duration unit=60 ;; esac
case $number in ''|0*|*[!0-9]*|?????*) usage ;; esac
seconds=$((number * unit))

dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
/usr/bin/xcrun swiftc -O -o "$dir/load" - <<'SOURCE'
import Foundation
import IOKit
import Metal
import os

// The shell exec'd us, so the temporary binary is removed here.
func removeBinary() {
    unlink(CommandLine.arguments[0])
    rmdir((CommandLine.arguments[0] as NSString).deletingLastPathComponent)
}

func fail(_ message: String) -> Never {
    removeBinary()
    fputs("\n\(message)\n", stderr)
    exit(1)
}

let target = Double(CommandLine.arguments[1])! / 100
let seconds = Int(CommandLine.arguments[2])!
let host = mach_host_self()

// MARK: System-wide usage, 0...1

func cpuTicks() -> (busy: UInt32, idle: UInt32) {
    var info = host_cpu_load_info()
    var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { fail("Cannot read CPU usage.") }
    let t = info.cpu_ticks
    return (t.0 &+ t.1 &+ t.3, t.2)
}

// Same definition as "Memory Used" in Activity Monitor: app + wired + compressed.
func memoryUsed() -> Double {
    var info = vm_statistics64()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics64(host, HOST_VM_INFO64, $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { fail("Cannot read memory usage.") }
    let pages = Double(info.internal_page_count) - Double(info.purgeable_count)
        + Double(info.wire_count) + Double(info.compressor_page_count)
    return pages * Double(getpagesize()) / Double(ProcessInfo.processInfo.physicalMemory)
}

func gpuUsed() -> Double {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
    defer { IOObjectRelease(service) }
    let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, nil, 0)?
        .takeRetainedValue() as? [String: Any]
    guard let value = stats?["Device Utilization %"] as? Int else { fail("Cannot read GPU usage.") }
    return Double(value) / 100
}

// MARK: Load

let cpuDuty = OSAllocatedUnfairLock(initialState: target)
let gpuDuty = OSAllocatedUnfairLock(initialState: target)

func cpuLoad() {
    var x = 1.0
    while true {
        let duty = cpuDuty.withLock { $0 }
        let end = DispatchTime.now().uptimeNanoseconds + UInt64(duty * 50_000_000)
        while DispatchTime.now().uptimeNanoseconds < end {
            for _ in 0..<2000 { x = (x * 1.0000001 + 0.5).squareRoot() }
        }
        if x.isNaN { fail("CPU arithmetic error.") }
        usleep(UInt32((1 - duty) * 50_000))
    }
}

func gpuLoad(_ queue: MTLCommandQueue, _ pipeline: MTLComputePipelineState, _ buffer: MTLBuffer) {
    var rounds: UInt32 = 500
    while true {
        autoreleasepool {
            guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
                fail("Cannot submit GPU work.")
            }
            encoder.setComputePipelineState(pipeline)
            encoder.setBuffer(buffer, offset: 0, index: 0)
            encoder.setBytes(&rounds, length: 4, index: 1)
            encoder.dispatchThreads(MTLSize(width: buffer.length / 4, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth, height: 1, depth: 1))
            encoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            if let error = command.error { fail("GPU error: \(error.localizedDescription)") }
            let busy = max(command.gpuEndTime - command.gpuStartTime, 0.0001)
            // Short batches (about 8 ms) keep the display responsive.
            rounds = UInt32(min(max(Double(rounds) * min(0.008 / busy, 2), 10), 1_000_000))
            let duty = max(gpuDuty.withLock { $0 }, 0.02)
            usleep(UInt32(busy * (1 - duty) / duty * 1_000_000))
        }
    }
}

let chunk = 64 << 20
var chunks: [UnsafeMutableRawPointer] = []

func adjustMemory() {
    let step = Double(chunk) / Double(ProcessInfo.processInfo.physicalMemory)
    var delta = Int(((target - memoryUsed()) / step).rounded(.towardZero))
    while delta < 0, let last = chunks.popLast() {
        munmap(last, chunk)
        delta += 1
    }
    // At most 1 GiB per second, so usage is re-read while it grows.
    for _ in 0..<min(max(delta, 0), 16) {
        guard let p = mmap(nil, chunk, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0), p != MAP_FAILED else {
            fail("Cannot allocate memory.")
        }
        arc4random_buf(p, chunk) // Random data cannot be compressed away.
        chunks.append(p)
    }
    for p in chunks { // Keep the pages active.
        for offset in stride(from: 0, to: chunk, by: Int(getpagesize())) {
            p.storeBytes(of: UInt8(truncatingIfNeeded: offset >> 14), toByteOffset: offset, as: UInt8.self)
        }
    }
}

// MARK: Run

let shader = """
#include <metal_stdlib>
using namespace metal;
kernel void burn(device float *out [[buffer(0)]], constant uint &rounds [[buffer(1)]], uint i [[thread_position_in_grid]]) {
    float x = float(i);
    for (uint n = 0; n < rounds; n++) x = fma(sin(x), 1.5f, 0.5f);
    out[i] = x;
}
"""
guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
      let buffer = device.makeBuffer(length: 4 << 18, options: .storageModePrivate),
      let function = try? device.makeLibrary(source: shader, options: nil).makeFunction(name: "burn"),
      let pipeline = try? device.makeComputePipelineState(function: function) else { fail("Metal GPU is unavailable.") }
removeBinary() // Only now: Metal needs the file while it starts.

let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Load test")
setbuf(stdout, nil)
print("Target \(Int(target * 100))% CPU, RAM and GPU for \(seconds)s. Press Ctrl+C to stop.")
if memoryUsed() > target { print("RAM is already above the target, so no extra RAM will be used.") }

var ticks = cpuTicks()
for _ in 0..<ProcessInfo.processInfo.activeProcessorCount { Thread.detachNewThread(cpuLoad) }
Thread.detachNewThread { gpuLoad(queue, pipeline, buffer) }

func steer(_ duty: OSAllocatedUnfairLock<Double>, _ used: Double) {
    duty.withLock { $0 = min(max($0 + 0.3 * (target - used), 0), 1) }
}

let warmup = 10
var sum = (cpu: 0.0, ram: 0.0, gpu: 0.0), samples = 0.0
let start = ProcessInfo.processInfo.systemUptime
var elapsed = 0
while elapsed < seconds {
    adjustMemory()
    Thread.sleep(forTimeInterval: 1)
    elapsed = Int(ProcessInfo.processInfo.systemUptime - start)

    let now = cpuTicks()
    let busy = Double(now.busy &- ticks.busy), idle = Double(now.idle &- ticks.idle)
    ticks = now
    let cpu = busy / max(busy + idle, 1), ram = memoryUsed(), gpu = gpuUsed()
    steer(cpuDuty, cpu)
    steer(gpuDuty, gpu)
    if elapsed > warmup { sum.cpu += cpu; sum.ram += ram; sum.gpu += gpu; samples += 1 }

    let heat = ProcessInfo.processInfo.thermalState
    let label = ["normal", "warm", "hot", "critical"][min(heat.rawValue, 3)]
    print(String(format: "\r%4ds  CPU %3.0f%%  RAM %3.0f%%  GPU %3.0f%%  heat: %@   ", elapsed, cpu * 100, ram * 100, gpu * 100, label), terminator: "")
    if heat == .critical { fail("Stopped: the Mac is critically hot.") }
}
print("\nDone.")
if samples > 0 {
    print(String(format: "Average after %ds warm-up: CPU %.0f%%  RAM %.0f%%  GPU %.0f%%", warmup, sum.cpu / samples * 100, sum.ram / samples * 100, sum.gpu / samples * 100))
}
SOURCE
trap - EXIT
exec "$dir/load" "$percent" "$seconds"
