import Foundation
import Darwin

/// Samples CPU, memory and disk I/O of the running program once a second for the
/// Debug navigator gauges (like Xcode's CPU / Memory / Disk reports).
@MainActor
@Observable
final class ProcessMonitor {
    struct Sample {
        var cpuTimeNs: UInt64
        var residentBytes: UInt64
        var diskBytes: UInt64
    }

    private(set) var pid: Int32?
    private(set) var cpuPercent: Double = 0
    private(set) var memoryBytes: UInt64 = 0
    private(set) var diskBytesPerSecond: Double = 0
    private(set) var cpuHistory: [Double] = []
    private(set) var memoryHistory: [Double] = []
    private(set) var peakMemory: UInt64 = 0
    private(set) var startDate: Date?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var last: (sample: Sample, wallNs: UInt64)?

    static let historyLength = 60

    var isRunning: Bool { pid != nil }

    func start(pid: Int32) {
        stop()
        self.pid = pid
        cpuPercent = 0
        memoryBytes = 0
        diskBytesPerSecond = 0
        cpuHistory = []
        memoryHistory = []
        peakMemory = 0
        startDate = Date()
        last = nil
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        pid = nil
    }

    private func tick() {
        guard let pid, let sample = Self.sample(pid: pid) else {
            if let pid, kill(pid, 0) != 0 { stop() }
            return
        }
        let now = DispatchTime.now().uptimeNanoseconds
        if let last {
            let dt = Double(now - last.wallNs)
            if dt > 0 {
                let dCPU = Double(sample.cpuTimeNs &- last.sample.cpuTimeNs)
                cpuPercent = max(0, dCPU / dt * 100)
                diskBytesPerSecond = max(0, Double(sample.diskBytes &- last.sample.diskBytes) / (dt / 1e9))
            }
        }
        memoryBytes = sample.residentBytes
        peakMemory = max(peakMemory, memoryBytes)
        cpuHistory.append(cpuPercent)
        memoryHistory.append(Double(memoryBytes))
        if cpuHistory.count > Self.historyLength { cpuHistory.removeFirst(cpuHistory.count - Self.historyLength) }
        if memoryHistory.count > Self.historyLength { memoryHistory.removeFirst(memoryHistory.count - Self.historyLength) }
        last = (sample, now)
    }

    nonisolated static func sample(pid: Int32) -> Sample? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return nil }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        // pti_total_* are Mach absolute time units on Apple silicon.
        let ticks = info.pti_total_user + info.pti_total_system
        let ns = ticks * UInt64(timebase.numer) / UInt64(max(1, timebase.denom))
        var usage = rusage_info_v2()
        let disk: UInt64 = withUnsafeMutablePointer(to: &usage) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { raw in
                proc_pid_rusage(pid, RUSAGE_INFO_V2, raw) == 0 ? ptr.pointee.ri_diskio_bytesread + ptr.pointee.ri_diskio_byteswritten : 0
            }
        }
        return Sample(cpuTimeNs: ns, residentBytes: info.pti_resident_size, diskBytes: disk)
    }

    static func format(bytes: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
    }
}
