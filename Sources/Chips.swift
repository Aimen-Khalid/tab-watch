import Foundation
import IOKit

/// The graphics chip: how busy it is, and how long each program has used it.
enum Graphics {
    struct Reading { var busy: Double?; var seconds: [pid_t: Double] = [:] }

    static func read() -> Reading {
        var out = Reading(), list: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &list) == KERN_SUCCESS else { return out }
        defer { IOObjectRelease(list) }
        while case let chip = IOIteratorNext(list), chip != 0 {
            defer { IOObjectRelease(chip) }
            if let s = property(chip, "PerformanceStatistics") as? [String: Any], let u = s["Device Utilization %"] as? NSNumber { out.busy = max(out.busy ?? 0, min(100, u.doubleValue)) }
            var users: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(chip, kIOServicePlane, &users) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(users) }
            while case let user = IOIteratorNext(users), user != 0 {
                defer { IOObjectRelease(user) }
                // "pid 416, WindowServer"
                guard let who = property(user, "IOUserClientCreator") as? String, who.hasPrefix("pid "), let pid = pid_t(who.dropFirst(4).prefix { $0.isNumber }),
                      let use = property(user, "AppUsage") as? [[String: Any]] else { continue }
                out.seconds[pid, default: 0] += use.reduce(0) { $0 + (($1["accumulatedGPUTime"] as? NSNumber)?.doubleValue ?? 0) } / 1e9
            }
        }
        return out
    }
    private static func property(_ e: io_registry_entry_t, _ k: String) -> Any? { IORegistryEntryCreateCFProperty(e, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
}

/// The fan, read from the chip that controls it. Only ever read: nothing here can change its speed.
final class Fan {
    struct Reading { let rpm: Double, top: Double }
    private struct Version { var a: UInt8 = 0, b: UInt8 = 0, c: UInt8 = 0, d: UInt8 = 0; var release: UInt16 = 0 }
    private struct Limits { var version: UInt16 = 0, length: UInt16 = 0; var cpu: UInt32 = 0, gpu: UInt32 = 0, mem: UInt32 = 0 }
    private struct Info { var size: UInt32 = 0, type: UInt32 = 0; var attributes: UInt8 = 0; var pad: (UInt8, UInt8, UInt8) = (0, 0, 0) }
    private typealias Bytes = (UInt64, UInt64, UInt64, UInt64)
    private struct Packet { var key: UInt32 = 0; var version = Version(); var limits = Limits(); var info = Info(); var result: UInt8 = 0, status: UInt8 = 0, command: UInt8 = 0; var index: UInt32 = 0; var bytes: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0, 0, 0, 0) }
    private var link: io_connect_t = 0

    init() {
        guard MemoryLayout<Packet>.stride == 80 else { return }     // the size the chip expects
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC")); guard s != 0 else { return }
        if IOServiceOpen(s, mach_task_self_, 0, &link) != KERN_SUCCESS { link = 0 }
        IOObjectRelease(s)
    }
    deinit { if link != 0 { IOServiceClose(link) } }

    private func call(_ p: inout Packet) -> Packet? {
        var out = Packet(), n = MemoryLayout<Packet>.stride
        return IOConnectCallStructMethod(link, 2, &p, n, &out, &n) == KERN_SUCCESS && out.result == 0 ? out : nil
    }
    private func value(_ name: String) -> Double? {
        guard link != 0 else { return nil }
        var ask = Packet(); ask.key = name.utf8.reduce(0) { $0 << 8 | UInt32($1) }; ask.command = 9        // about the value
        guard let about = call(&ask) else { return nil }
        ask.info.size = about.info.size; ask.command = 5                                                      // the value itself
        guard let got = call(&ask) else { return nil }
        let raw = withUnsafeBytes(of: got.bytes) { Array($0.prefix(Int(about.info.size))) }
        switch about.info.type {
        case 0x666C7420 where raw.count == 4: return Double(raw.withUnsafeBytes { $0.loadUnaligned(as: Float32.self) })     // "flt "
        case 0x66706532 where raw.count == 2: return Double(UInt16(raw[0]) << 8 | UInt16(raw[1])) / 4                     // "fpe2", older Macs
        case 0x75693820 where raw.count == 1: return Double(raw[0])                                                       // "ui8 "
        default: return nil
        }
    }
    /// The fastest fan, or nil on a Mac without one or that does not answer.
    func read() -> Reading? {
        guard let n = value("FNum"), n >= 1 else { return nil }
        return (0..<min(Int(n), 4)).compactMap { i in value("F\(i)Ac").map { Reading(rpm: max(0, $0), top: value("F\(i)Mx") ?? 0) } }.max { $0.rpm < $1.rpm }
    }
}
