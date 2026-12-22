import Darwin
import DevDataCore
#if os(iOS)
    import os
#endif

public enum SystemMemory {
    public static let memoryGuard = MemoryGuard { available() }

    /// Bytes the app can still use. On iPhone and iPad this is the system's own limit for the app.
    public static func available() -> Int? {
        #if os(iOS) && !targetEnvironment(simulator)
            return os_proc_available_memory()
        #else
            var statistics = vm_statistics64()
            var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
            let result = withUnsafeMutablePointer(to: &statistics) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
            }
            guard result == KERN_SUCCESS else { return nil }
            // Free pages, and pages the system can take back at once.
            let pages = Int(statistics.free_count) + Int(statistics.inactive_count) + Int(statistics.purgeable_count)
            return pages * Int(getpagesize())
        #endif
    }

    /// Memory the app uses now and the most it has used, as shown in Activity Monitor.
    public static func used() -> (now: Int, peak: Int)? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        return (Int(info.phys_footprint), Int(info.ledger_phys_footprint_peak))
    }
}
