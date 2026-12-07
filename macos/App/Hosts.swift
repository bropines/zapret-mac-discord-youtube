import Foundation

/// The `/etc/hosts` side of the bypass.
///
/// Some blocks are not done by name but by address: the packet to the service's own anycast
/// address never arrives, with SNI or without it, so there is nothing for the engine to break up.
/// Cloudflare and Fastly serve every customer of theirs from any of their nodes and pick the site
/// by the name in SNI, so the same site opens through a neighbour's address. Pointing the name at
/// such a node is what this file is for; the candidates live in `hosts-candidates.tsv`.
///
/// Nothing here writes anything: it reads the table, checks which addresses actually answer and
/// builds the text of the block. The user reads that text and confirms it, and only then the
/// privileged `update-hosts.sh` writes it — and checks every line against the same table again.
struct HostsGroup {
    let id: String
    let hosts: [String]
    let ips: [String]
}

/// What the check found for one group: which addresses completed a TLS handshake for the group's
/// first host, and which of the group's hosts answered through the best of them.
struct HostsProbe {
    let group: HostsGroup
    let aliveIPs: [String]
    let deadHosts: [String]

    var isUsable: Bool { !aliveIPs.isEmpty && deadHosts.count < group.hosts.count }
}

enum Hosts {
    static let beginMarker = "# >>> ZapretMac 2 hosts (managed automatically) >>>"
    static let endMarker = "# <<< ZapretMac 2 hosts <<<"
    static let systemFile = URL(fileURLWithPath: "/etc/hosts")
    /// macOS hands every address of a name to the connection and tries them in turn, so several
    /// are better than one — but the block should stay short enough to read in one screen.
    static let maxAddressesPerHost = 3

    // MARK: - The table

    static func groups(from url: URL) throws -> [HostsGroup] {
        let text = try String(contentsOf: url, encoding: .utf8)
        var result: [HostsGroup] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let raw = String(line)
            if raw.hasPrefix("#") || raw.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            let fields = raw.components(separatedBy: "\t")
            guard fields.count >= 3 else { continue }
            let hosts = fields[1].split(separator: " ").map(String.init)
            let ips = fields[2].split(separator: " ").map(String.init)
            guard !fields[0].isEmpty, !hosts.isEmpty, !ips.isEmpty else { continue }
            result.append(HostsGroup(id: fields[0], hosts: hosts, ips: ips))
        }
        return result
    }

    // MARK: - The block in /etc/hosts

    /// The lines of our block in the system file, without the markers. Empty when there is none.
    static func currentBlock() -> [String] {
        guard let text = try? String(contentsOf: systemFile, encoding: .utf8) else { return [] }
        var lines: [String] = []
        var inside = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let raw = String(line)
            if raw == beginMarker { inside = true; continue }
            if raw == endMarker { break }
            if inside, !raw.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(raw) }
        }
        return lines
    }

    /// The text the user confirms and the service writes: one `address name` line per pair.
    static func block(from probes: [HostsProbe], selected: Set<String>) -> String {
        var lines: [String] = []
        for probe in probes where selected.contains(probe.group.id) {
            let ips = Array(probe.aliveIPs.prefix(maxAddressesPerHost))
            guard !ips.isEmpty else { continue }
            let hosts = probe.group.hosts.filter { !probe.deadHosts.contains($0) }
            for host in hosts {
                for ip in ips { lines.append("\(ip) \(host)") }
            }
        }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Checking the addresses

    /// Checks every address of every group, in parallel. `progress` is called on an arbitrary queue
    /// after each group, so the window can show how far it got.
    static func probeAll(_ groups: [HostsGroup], progress: ((Int, Int) -> Void)? = nil) -> [HostsProbe] {
        var result = [HostsProbe?](repeating: nil, count: groups.count)
        let lock = NSLock()
        var done = 0
        DispatchQueue.concurrentPerform(iterations: groups.count) { index in
            let probe = self.probe(groups[index])
            lock.lock()
            result[index] = probe
            done += 1
            let finished = done
            lock.unlock()
            progress?(finished, groups.count)
        }
        return result.compactMap { $0 }
    }

    private static func probe(_ group: HostsGroup) -> HostsProbe {
        // One check per address, against the group's first host: the addresses of a group are nodes
        // of one CDN, so they either serve the group or they do not.
        let probeHost = group.hosts[0]
        var alive = [String?](repeating: nil, count: group.ips.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: group.ips.count) { index in
            let ip = group.ips[index]
            let ok = handshakes(host: probeHost, ip: ip)
            lock.lock()
            alive[index] = ok ? ip : nil
            lock.unlock()
        }
        let aliveIPs = alive.compactMap { $0 }
        guard let best = aliveIPs.first else {
            return HostsProbe(group: group, aliveIPs: [], deadHosts: group.hosts)
        }
        // Then each remaining host once, through the first working address: a name can live on
        // another CDN than the rest of its group, and a line that leads nowhere is worse than none.
        let rest = Array(group.hosts.dropFirst())
        var dead = [String?](repeating: nil, count: rest.count)
        if !rest.isEmpty {
            DispatchQueue.concurrentPerform(iterations: rest.count) { index in
                let host = rest[index]
                let ok = handshakes(host: host, ip: best)
                lock.lock()
                dead[index] = ok ? nil : host
                lock.unlock()
            }
        }
        return HostsProbe(group: group, aliveIPs: aliveIPs, deadHosts: dead.compactMap { $0 })
    }

    /// True when TLS to `ip` completes for `host` and the server answers something. Any HTTP code
    /// counts: 403 or 404 still means the handshake went through, which is what the block changes.
    /// `--noproxy` on purpose — an entry in `/etc/hosts` only affects direct connections, so a
    /// check that went through a proxy would say nothing about it.
    private static func handshakes(host: String, ip: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = [
            "--noproxy", "*",
            "--resolve", "\(host):443:\(ip)",
            "--connect-timeout", "4",
            "--max-time", "8",
            "-s", "-o", "/dev/null",
            "https://\(host)/"
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return false
        }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
