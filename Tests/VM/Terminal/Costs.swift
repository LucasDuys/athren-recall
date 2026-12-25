import Foundation

extension TerminalLive {
    static func processCost(_ pid: pid_t = getpid()) throws -> rusage_info_v6 {
        var stats = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        try check(status == 0, "Process cost unavailable.")
        return stats
    }

    // Collect the parent's reaped CPU separately. It includes a model worker
    // that started and exited entirely between two observations.
    static func sampleUsage(_ args: ArraySlice<String>) throws {
        let pids = args.compactMap { pid_t($0) }
        try check(NSHomeDirectory() == "/Users/admin" && FileManager.default.currentDirectoryPath == "/Users/admin/lab"
            && FileManager.default.fileExists(atPath: "/Users/admin/.recall-lab-ready")
            && (1...2).contains(args.count) && Set(pids).count == args.count && pids.allSatisfy { $0 > 1 },
            "Expected the Recall processes in the disposable VM.")
        var scale = mach_timebase_info_data_t()
        try check(mach_timebase_info(&scale) == KERN_SUCCESS && scale.denom > 0, "Process time unavailable.")
        func ns(_ ticks: UInt64) -> UInt64 { ticks * UInt64(scale.numer) / UInt64(scale.denom) }
        for pid in pids {
            let r = try processCost(pid)
            print(pid, r.ri_proc_start_abstime, ns(r.ri_user_time + r.ri_system_time),
                  ns(r.ri_child_user_time + r.ri_child_system_time), r.ri_resident_size / 1024,
                  r.ri_phys_footprint / 1024, r.ri_diskio_byteswritten)
        }
    }
}
