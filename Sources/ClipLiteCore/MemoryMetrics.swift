import Darwin
import Foundation

public enum MemoryMetrics {
    /// Returns the process physical memory footprint in bytes (matching Activity Monitor's Memory column).
    public static func currentPhysicalFootprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return info.phys_footprint
    }

    public static func formattedFootprint() -> String {
        let bytes = Int64(currentPhysicalFootprintBytes())
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory)
    }
}
