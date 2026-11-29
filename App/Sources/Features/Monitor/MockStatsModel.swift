import CleanCoreKit
import Foundation
import Observation

/// Simulated live readings, sampled once a second. WP5 replaces this with `SystemStatsService`
/// (host_processor_info, host_statistics64, libproc); views read the same properties.
@MainActor
@Observable
final class MockStatsModel {
    private(set) var cpu: [Double] = []          // total %, last 60 s
    private(set) var cpuSystem: [Double] = []
    private(set) var cores: [Double] = [34, 22, 18, 12, 9, 7, 11, 6, 8, 5]
    private(set) var memory: [Double] = []       // % used
    private(set) var down: [Double] = []         // MB/s
    private(set) var up: [Double] = []
    private var timer: Task<Void, Never>?
    private var generator = SeededRandom(seed: 42)

    let memoryUsedGB = 12.4
    let memoryTotalGB = 16.0
    let pressure: SystemSnapshot.MemoryPressure = .normal
    let batteryPercent = 82
    let batteryHealth = 87
    let batteryCycles = 412

    init() {
        // Split into a typed helper: the inline expressions were too slow for the type checker
        // (Xcode 26 fails the build with "unable to type-check this expression in reasonable time").
        cpu = (0..<60).map { i in Self.sample(i, base: 17, wave: 7, noise: 12, floor: 3, random: generator.next()) }
        cpuSystem = (0..<60).map { i in Self.sample(i, base: 6, wave: 2, noise: 4, floor: 1, random: generator.next()) }
        memory = (0..<60).map { i in Self.sample(i, base: 44, wave: 0, noise: 6, floor: 0, random: generator.next()) }
        down = (0..<40).map { i in Self.sample(i, base: 2.2, wave: 1, noise: 1.6, floor: 0.2, random: generator.next()) }
        up = (0..<40).map { i in Self.sample(i, base: 0.2, wave: 0, noise: 0.15, floor: 0.02, random: generator.next()) }
    }

    private static func sample(_ i: Int, base: Double, wave: Double, noise: Double, floor: Double, random: Double) -> Double {
        let waveValue: Double = sin(Double(i) / 4) * wave
        let noiseValue: Double = (random - 0.5) * noise
        return max(floor, base + waveValue + noiseValue)
    }

    func start() {
        guard timer == nil else { return }
        timer = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.tick()
            }
        }
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    var cpuNow: Double { cpu.last ?? 0 }
    var cpuSystemNow: Double { cpuSystem.last ?? 0 }
    var downNow: Double { down.last ?? 0 }
    var upNow: Double { up.last ?? 0 }

    private func tick() {
        func push(_ a: inout [Double], _ v: Double) { a.removeFirst(); a.append(v) }
        push(&cpu, min(60, max(4, cpuNow + (generator.next() - 0.5) * 9)))
        push(&cpuSystem, min(14, max(2, cpuSystemNow + (generator.next() - 0.5) * 3)))
        push(&memory, min(60, max(38, (memory.last ?? 44) + (generator.next() - 0.5) * 2)))
        push(&down, max(0.2, downNow + (generator.next() - 0.5) * 1.2))
        push(&up, max(0.02, upNow + (generator.next() - 0.5) * 0.12))
        cores = cores.map { min(90, max(2, $0 + (generator.next() - 0.5) * 10)) }
    }
}

/// Deterministic generator so screenshots look the same on every launch.
struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 11) / Double(1 << 53)
    }
}
