import Foundation
#if os(macOS)
import IOKit.ps
#endif

/// The Mac itself, for the status bar: battery (percent, charging, time left), CPU use, memory
/// and the thermal state (macOS does not give apps the temperature; this is its own summary).
/// Sampled every 2 seconds while the bar is on screen.
@MainActor
final class MacMonitor: ObservableObject {
    static let shared = MacMonitor()

    struct Sample: Equatable {
        var batteryPercent: Int?
        var charging = false
        var minutesLeft: Int?
        var cpuPercent: Double?
        var memoryUsedGB: Double?
        var memoryTotalGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        var thermal = ProcessInfo.processInfo.thermalState
    }

    @Published private(set) var sample = Sample()
    private var timer: Timer?
    private var users = 0
    private var lastTicks: (busy: UInt64, total: UInt64)?

    func begin() {
        users += 1
        guard timer == nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated { MacMonitor.shared.refresh() }
        }
    }

    func end() {
        users = max(0, users - 1)
        if users == 0 { timer?.invalidate(); timer = nil; lastTicks = nil }
    }

    private func refresh() {
        var s = Sample()
        #if os(macOS)
        // Battery (none on a desktop Mac).
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for source in list {
                guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                      (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
                if let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 {
                    s.batteryPercent = cur * 100 / max
                }
                s.charging = (d[kIOPSIsChargingKey] as? Bool) ?? false
                let minutes = s.charging ? d[kIOPSTimeToFullChargeKey] as? Int : d[kIOPSTimeToEmptyKey] as? Int
                if let minutes, minutes > 0 { s.minutesLeft = minutes }
            }
        }
        #endif
        // CPU: busy share of all cores since the last sample.
        var count: mach_msg_type_number_t = 0
        var cpuInfo: processor_info_array_t?
        var cpus: natural_t = 0
        if host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpus, &cpuInfo, &count) == KERN_SUCCESS, let cpuInfo {
            var busy: UInt64 = 0, total: UInt64 = 0
            for i in 0..<Int(cpus) {
                let base = Int(CPU_STATE_MAX) * i
                let user = UInt64(cpuInfo[base + Int(CPU_STATE_USER)]), system = UInt64(cpuInfo[base + Int(CPU_STATE_SYSTEM)])
                let nice = UInt64(cpuInfo[base + Int(CPU_STATE_NICE)]), idle = UInt64(cpuInfo[base + Int(CPU_STATE_IDLE)])
                busy += user + system + nice
                total += user + system + nice + idle
            }
            if let last = lastTicks, total > last.total { s.cpuPercent = Double(busy - last.busy) / Double(total - last.total) * 100 }
            lastTicks = (busy, total)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: cpuInfo), vm_size_t(Int(count) * MemoryLayout<integer_t>.stride))
        }
        // Memory in use: active + wired + compressed, as Activity Monitor counts it.
        var stats = vm_statistics64()
        var size = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &size) }
        }
        if ok == KERN_SUCCESS {
            let page = Double(vm_kernel_page_size)
            let used = Double(stats.active_count + stats.wire_count + stats.compressor_page_count) * page
            s.memoryUsedGB = used / 1_073_741_824
        }
        s.thermal = ProcessInfo.processInfo.thermalState
        sample = s
    }
}
