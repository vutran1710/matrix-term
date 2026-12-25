// Asks the system about running programs: what they are called and which folder they are in.
import Darwin
import Foundation

enum ProcessInspection {
    static func folder(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }

    /// The name it was started by. The file's own name can be something else, such as a version number.
    static func name(of pid: pid_t) -> String? {
        var query = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&query, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var raw = [UInt8](repeating: 0, count: size)
        guard sysctl(&query, 3, &raw, &size, nil, 0) == 0, size > 4 else { return nil }
        // An argument count, the file's path, padding zeros, then the arguments.
        let first = raw[4..<size].drop { $0 != 0 }.drop { $0 == 0 }.prefix { $0 != 0 }
        let name = (String(decoding: first, as: UTF8.self) as NSString).lastPathComponent
        return name.isEmpty ? nil : name
    }
}

/// A file path as it has to be typed at a shell prompt.
public func shellEscaped(_ path: String) -> String {
    if path.contains(where: \.isNewline) { return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    return path.reduce(into: "") { out, c in
        if !(c.isLetter || c.isNumber || "/._-+,:@%=".contains(c)) { out.append("\\") }
        out.append(c)
    }
}
