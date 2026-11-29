import Foundation

enum DnsProvider: String, CaseIterable, Equatable {
    case cloudflare = "Cloudflare"
    case google = "Google"
    case dhcp = "DHCP"

    var servers: [String] {
        switch self {
        case .cloudflare:
            return ["1.1.1.1", "1.0.0.1", "2606:4700:4700::1111", "2606:4700:4700::1001"]
        case .google:
            return ["8.8.8.8", "8.8.4.4", "2001:4860:4860::8888", "2001:4860:4860::8844"]
        case .dhcp:
            return []
        }
    }
}

enum DnsSelection: Equatable {
    case pending
    case provider(DnsProvider)
    case custom
}

enum DnsControl {
    static let networkService = "Wi-Fi"

    static func classify(getDnsServersOutput: String) -> DnsSelection {
        let servers = getDnsServersOutput
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if servers.contains(where: { $0.contains("There aren't any DNS Servers") }) {
            return .provider(.dhcp)
        }
        if servers.isEmpty {
            return .custom
        }
        for provider in DnsProvider.allCases where !provider.servers.isEmpty {
            if Set(provider.servers) == Set(servers) {
                return .provider(provider)
            }
        }
        return .custom
    }

    static func setDnsServersArguments(
        provider: DnsProvider,
        networkService: String = networkService
    ) -> [String] {
        var arguments = ["-setdnsservers", networkService]
        arguments += provider.servers.isEmpty ? ["empty"] : provider.servers
        return arguments
    }
}

final class DnsSwitchController {
    private(set) var selection: DnsSelection = .pending

    private var running = false
    private var pending: (arguments: [String], completion: (String) -> Void)?

    func read(completion: @escaping (DnsSelection) -> Void) {
        run(arguments: ["-getdnsservers", DnsControl.networkService]) { [weak self] output in
            guard let self else { return }
            self.selection = DnsControl.classify(getDnsServersOutput: output)
            completion(self.selection)
        }
    }

    func apply(_ provider: DnsProvider, completion: @escaping (DnsSelection) -> Void) {
        run(arguments: DnsControl.setDnsServersArguments(provider: provider)) { [weak self] _ in
            self?.read(completion: completion)
        }
    }

    private func run(arguments: [String], completion: @escaping (String) -> Void) {
        if running {
            pending = (arguments, completion)
            return
        }
        running = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let task = Process()
            let pipe = Pipe()
            task.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
            task.arguments = arguments
            task.standardOutput = pipe
            task.standardError = FileHandle.nullDevice
            let output: String
            do {
                try task.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                output = task.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : ""
            } catch {
                output = ""
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.running = false
                completion(output)
                if let next = self.pending {
                    self.pending = nil
                    self.run(arguments: next.arguments, completion: next.completion)
                }
            }
        }
    }
}

enum DnsLatency {
    static let queryDomain = "apple.com"

    static let samplesPerProvider = 2

    static func bestSample(of samples: [Int?]) -> Int? {
        samples.compactMap { $0 }.min()
    }

    static func measurementTarget(provider: DnsProvider, systemResolvers: [String]) -> String? {
        switch provider {
        case .cloudflare:
            return "1.1.1.1"
        case .google:
            return "8.8.8.8"
        case .dhcp:
            return systemResolvers.first
        }
    }

    static func parseDigQueryTime(_ output: String) -> Int? {
        for line in output.split(separator: "\n") {
            guard let range = line.range(of: "Query time:") else { continue }
            let fields = line[range.upperBound...].split(separator: " ")
            if let first = fields.first, let milliseconds = Int(first) {
                return milliseconds
            }
        }
        return nil
    }

    static func systemResolverServers(scutilDnsOutput: String) -> [String] {
        var servers: [String] = []
        for line in scutilDnsOutput.split(separator: "\n") {
            guard let range = line.range(of: "nameserver[") else { continue }
            let tail = line[range.upperBound...]
            guard let bracket = tail.firstIndex(of: "]") else { continue }
            let address = tail[tail.index(after: bracket)...]
                .drop(while: { $0 == " " || $0 == ":" || $0 == "\t" })
                .trimmingCharacters(in: .whitespaces)
            guard !address.isEmpty else { continue }
            if address.hasPrefix("100.100.100.100") || address.hasPrefix("fd7a:") { continue }
            if !servers.contains(address) {
                servers.append(address)
            }
        }
        return servers
    }
}

final class DnsLatencyController {
    private(set) var milliseconds: [DnsProvider: Int?] = [:]

    private var running = false

    func measure(completion: @escaping ([DnsProvider: Int?]) -> Void) {
        guard !running else { return }
        running = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var results: [DnsProvider: Int?] = [:]
            let systemResolvers = DnsLatency.systemResolverServers(
                scutilDnsOutput: Self.run(path: "/usr/sbin/scutil", arguments: ["--dns"]) ?? ""
            )
            for provider in DnsProvider.allCases {
                guard let target = DnsLatency.measurementTarget(
                    provider: provider,
                    systemResolvers: systemResolvers
                ) else {
                    results[provider] = nil
                    continue
                }
                var samples: [Int?] = []
                for _ in 0..<DnsLatency.samplesPerProvider {
                    let output = Self.run(
                        path: "/usr/bin/dig",
                        arguments: [
                            "+time=1", "+tries=1", "+noall", "+stats",
                            "@\(target)", DnsLatency.queryDomain,
                        ]
                    )
                    samples.append(output.flatMap(DnsLatency.parseDigQueryTime))
                }
                results[provider] = DnsLatency.bestSample(of: samples)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.running = false
                self.milliseconds = results
                completion(results)
            }
        }
    }

    private static func run(path: String, arguments: [String]) -> String? {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = arguments
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard task.terminationStatus == 0 else { return nil }
            return String(decoding: data, as: UTF8.self)
        } catch {
            return nil
        }
    }
}
