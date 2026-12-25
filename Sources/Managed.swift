import Foundation

/// Security and device management programs that companies and schools put on their Macs. They are shown, and never offered for turning off.
/// To add one, give a piece of its path in lower case and its name.
enum Managed {
    static let products: [(piece: String, name: String)] = [
        ("mosyle", "Mosyle"), ("/jamf", "Jamf"), ("jamfdaemon", "Jamf"), ("com.jamf", "Jamf"), ("kandji", "Kandji"), ("addigy", "Addigy"), ("hexnode", "Hexnode"),
        ("intunemdm", "Microsoft Intune"), ("microsoft intune", "Microsoft Intune"), ("wdavdaemon", "Microsoft Defender"), ("microsoft defender", "Microsoft Defender"),
        ("crowdstrike", "CrowdStrike Falcon"), ("/falcon.app/", "CrowdStrike Falcon"), ("sentinelone", "SentinelOne"), ("sentineld", "SentinelOne"), ("sentinelagent", "SentinelOne"),
        ("/ossec/", "Wazuh"), ("wazuh", "Wazuh"), ("sophos", "Sophos"), ("carbonblack", "Carbon Black"), ("cbagentd", "Carbon Black"), ("cortex xdr", "Cortex XDR"),
        ("/paloaltonetworks/traps", "Cortex XDR"), ("globalprotect", "GlobalProtect"), ("zscaler", "Zscaler"), ("netskope", "Netskope"), ("/opt/cisco/", "Cisco Secure Client"),
        ("cisco secure client", "Cisco Secure Client"), ("taniumclient", "Tanium"), ("rapid7", "Rapid7"), ("elastic-endpoint", "Elastic Endpoint"), ("malwarebytes", "Malwarebytes"), ("bitdefender", "Bitdefender"), ("com.eset", "ESET")]
    private static var known: [String: String?] = [:]
    private static let lock = NSLock()
    static func name(_ path: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        if let k = known[path] { return k }
        let p = path.lowercased(), n = products.first { p.contains($0.piece) }?.name
        if known.count > 4000 { known.removeAll() }
        known[path] = .some(n); return n
    }
}
