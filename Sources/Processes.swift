import Foundation
import Darwin

/// One running process, identified by pid plus start time so a reused pid is never mistaken for it.
struct Proc {
    let pid: pid_t
    let ppid: pid_t
    let start: Date
    let args: [String]
    let envSession: String?      // the Claude or Codex session it was started by, when it carries one
    var memory: UInt64 = 0       // physical footprint, the figure Activity Monitor shows
    var cpuSeconds: Double = 0
    var squeezed: UInt64 = 0     // part of its memory that is compressed or on the disk, at least
    var endedSeconds: Double = 0 // what the programs it started, and that have finished, had used
    var command: String { args.first ?? "" }
    func has(_ s: String) -> Bool { args.contains { $0.hasPrefix(s) } }
    func value(_ flag: String) -> String? {
        args.first { $0.hasPrefix(flag + "=") }.map { String($0.dropFirst(flag.count + 1)) }
    }
}

enum Sys {
    /// The programs people type commands into, or that run them.
    static let shells: Set<String> = ["zsh", "bash", "sh", "fish", "dash", "ksh", "tcsh", "csh", "nu", "xonsh", "elvish", "pwsh"]
    static func isShell(_ command: String) -> Bool { shells.contains((command as NSString).lastPathComponent.replacingOccurrences(of: "-", with: "")) }
    static let timebase: Double = {
        var t = mach_timebase_info_data_t(); mach_timebase_info(&t)
        return Double(t.numer) / Double(t.denom) / 1e9
    }()

    static func pids() -> [pid_t] {
        var list = [pid_t](repeating: 0, count: 8192)
        let n = proc_listallpids(&list, Int32(list.count * MemoryLayout<pid_t>.size))
        return n > 0 ? list.prefix(Int(n)).filter { $0 > 0 } : []
    }

    static func identity(_ pid: pid_t) -> (ppid: pid_t, start: Date)? {
        var b = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &b, size) == size, b.pbi_uid == getuid() else { return nil }
        return (pid_t(b.pbi_ppid),
                Date(timeIntervalSince1970: Double(b.pbi_start_tvsec) + Double(b.pbi_start_tvusec) / 1e6))
    }

    static func usage(_ pid: pid_t) -> (memory: UInt64, cpu: Double, ended: Double, resident: UInt64)? {
        var r = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &r) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard ok == 0 else { return nil }
        return (r.ri_phys_footprint, Double(r.ri_user_time + r.ri_system_time) * timebase, Double(r.ri_child_user_time + r.ri_child_system_time) * timebase, r.ri_resident_size)
    }

    /// Arguments, plus the environment value that names the owning session. Nothing else is kept.
    static func arguments(_ pid: pid_t) -> (args: [String], session: String?) {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return ([], nil) }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return ([], nil) }
        let argc = buf.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        var i = 4
        while i < size, buf[i] != 0 { i += 1 }
        while i < size, buf[i] == 0 { i += 1 }
        var args: [String] = [], session: String?
        // Codex inside a Claude session belongs to that session, so Claude's own mark comes first.
        let keys = ["CLAUDE_CODE_HOST_SESSION_ID=", "CODEX_SESSION_ID=", "CODEX_THREAD_ID="].map { Array($0.utf8) }
        var rank = keys.count
        while i < size {
            let s = i
            while i < size, buf[i] != 0 { i += 1 }
            if args.count < argc {
                args.append(String(decoding: buf[s..<i], as: UTF8.self))
            } else if i > s, buf[s] == 67, let k = keys.firstIndex(where: { i - s > $0.count && buf[s..<(s + $0.count)].elementsEqual($0) }), k < rank {
                rank = k; session = (k == 0 ? "" : CodexRecords.prefix) + String(decoding: buf[(s + keys[k].count)..<i], as: UTF8.self)
                if k == 0 { break }
            }
            i += 1
        }
        return (args, session)
    }

    /// The folder a program works in.
    static func folder(_ pid: pid_t) -> String? {
        var v = proc_vnodepathinfo(); let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &v, size) == size else { return nil }
        let p = withUnsafeBytes(of: &v.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return p.isEmpty || p == "/" ? nil : p
    }

    /// The files a program holds open.
    static func openFiles(_ pid: pid_t) -> [String] {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0), stride = MemoryLayout<proc_fdinfo>.stride
        guard bytes > 0 else { return [] }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 16)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))
        guard got > 0 else { return [] }
        return fds.prefix(Int(got) / stride).compactMap { fd in
            guard fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) else { return nil }
            var v = vnode_fdinfowithpath(); let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, 2 /* PROC_PIDFDVNODEPATHINFO */, &v, size) == size else { return nil }
            return withUnsafeBytes(of: &v.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
    }

    struct Sockets { var listening: Set<Int> = []; var connectedLocal: [Int: Int] = [:]; var remoteLoopback: Set<Int> = [] }

    static func sockets(_ pid: pid_t) -> Sockets {
        var out = Sockets()
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return out }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 16)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))
        guard got > 0 else { return out }
        for fd in fds.prefix(Int(got) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var si = socket_fdinfo()
            let sz = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, 3 /* PROC_PIDFDSOCKETINFO */, &si, sz) == sz,
                  si.psi.soi_kind == Int32(SOCKINFO_TCP) else { continue }
            let tcp = si.psi.soi_proto.pri_tcp
            let local = Int(UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport).byteSwapped)
            let remote = Int(UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_fport).byteSwapped)
            if tcp.tcpsi_state == 1 { out.listening.insert(local) }
            if tcp.tcpsi_state == 4 {
                out.connectedLocal[local, default: 0] += 1
                let a4 = tcp.tcpsi_ini.insi_faddr.ina_46.i46a_addr4.s_addr
                if UInt32(bigEndian: a4) >> 24 == 127 || tcp.tcpsi_ini.insi_vflag == 2 { out.remoteLoopback.insert(remote) }
            }
        }
        return out
    }

    /// macOS's own judgement, behind the green, yellow and red graph in Activity Monitor.
    enum Pressure: Int { case normal = 1, tight = 2, short = 4
        var text: String { self == .normal ? "Normal" : self == .tight ? "Getting tight" : "Too little" }
    }
    static func pressure() -> Pressure {
        var v: Int32 = 1, n = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &v, &n, nil, 0)
        return Pressure(rawValue: Int(v)) ?? .normal
    }
    struct Memory { var used: UInt64 = 0, onDisk: UInt64 = 0, stored: UInt64 = 0; var free: UInt64 { physicalMemory > used ? physicalMemory - used : 0 } }
    /// The same sum as "Memory Used" in Activity Monitor. Files kept for speed count as free, because macOS gives them up at once.
    static func memory() -> Memory {
        var v = vm_statistics64(), n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let ok = withUnsafeMutablePointer(to: &v) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &n) } }
        guard ok == KERN_SUCCESS else { return Memory() }
        let own = UInt64(v.internal_page_count) - min(UInt64(v.internal_page_count), UInt64(v.purgeable_count))
        var swap = xsw_usage(), size = MemoryLayout<xsw_usage>.size
        sysctlbyname("vm.swapusage", &swap, &size, nil, 0)
        return Memory(used: min((own + UInt64(v.wire_count) + UInt64(v.compressor_page_count)) * UInt64(vm_kernel_page_size), physicalMemory), onDisk: swap.xsu_used, stored: v.total_uncompressed_pages_in_compressor * UInt64(vm_kernel_page_size))
    }
    static var physicalMemory: UInt64 { ProcessInfo.processInfo.physicalMemory }
}
