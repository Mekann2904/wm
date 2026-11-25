import AppKit
import Darwin
import Foundation

enum CodingAgentKind: String, CaseIterable, Equatable {
    case pi = "Pi"
    case codex = "Codex"
}

enum CodingAgentState: Equatable {
    case working
    case idle
    case needsInfo
    case readyForHuman
    case needsTriage
}

enum CodingAgentSource: Equatable {
    case report
    case fallback
    case codex
    case remote
    case triage
}

struct CodingAgentSession: Equatable {
    let kind: CodingAgentKind
    let state: CodingAgentState
    let label: String
    let cwd: String?
    let pid: Int32
    let source: CodingAgentSource
    let host: String?

    var stateText: String {
        switch state {
        case .working: return "working"
        case .idle: return "idle"
        case .needsInfo: return "needs-info"
        case .readyForHuman: return "ready-for-human"
        case .needsTriage: return "needs-triage"
        }
    }
}

struct CodingAgentProcess: Equatable {
    let pid: Int32
    let kind: CodingAgentKind
}

enum AgentCardAction: Equatable {
    case focusLocalWindow(pid: Int32)
    case launchRemoteShell(host: String)
    case openWorkdir(cwd: String?)
    case dismissTriage(pid: Int32)
}

struct CodingAgentStatusRecord: Equatable {
    let pid: Int32
    let kind: CodingAgentKind
    let state: CodingAgentState
    let cwd: String?
    let updatedAt: Int64?
}

enum CodingAgentDetection {
    static func parse(_ output: String) -> [CodingAgentProcess] {
        output.split(separator: "\n").compactMap { rawLine in
            let fields = rawLine.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count == 2, let pid = Int32(fields[0]) else { return nil }
            guard let kind = identify(command: String(fields[1])) else { return nil }
            return CodingAgentProcess(pid: pid, kind: kind)
        }
    }

    static func parseStatusRecord(pid: Int32, json: Data) -> CodingAgentStatusRecord? {
        guard
            let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
            let agent = object["agent"] as? String,
            let kind = CodingAgentKind(rawValue: agent.capitalized),
            let stateText = object["state"] as? String
        else { return nil }
        let cwd = object["cwd"] as? String
        let updatedAt = (object["updatedAt"] as? NSNumber)?.int64Value
        return CodingAgentStatusRecord(
            pid: pid,
            kind: kind,
            state: parseStateText(stateText),
            cwd: cwd,
            updatedAt: updatedAt
        )
    }

    static func parseStateText(_ text: String) -> CodingAgentState {
        switch text {
        case "working": return .working
        case "needs-info": return .needsInfo
        case "ready-for-human": return .readyForHuman
        default: return .idle
        }
    }

    static func sessionLabel(cwd: String?, fallback: String) -> String {
        guard let cwd, let base = cwd.split(separator: "/").last, !base.isEmpty else { return fallback }
        return String(base)
    }

    static func isCardVisible(_ session: CodingAgentSession) -> Bool {
        switch session.source {
        case .report, .remote, .triage:
            return session.state == .needsInfo
                || session.state == .readyForHuman
                || session.state == .needsTriage
        case .fallback:
            return false
        case .codex:
            return session.state == .idle
        }
    }

    static func statusPillText(for state: CodingAgentState) -> String {
        switch state {
        case .working: return "WORKING"
        case .idle: return "IDLE"
        case .needsInfo: return "NEEDS INFO"
        case .readyForHuman: return "READY"
        case .needsTriage: return "CRASHED"
        }
    }

    static func cardClickAction(for session: CodingAgentSession) -> AgentCardAction? {
        if session.source == .triage {
            return .openWorkdir(cwd: session.cwd)
        }
        if let host = session.host, !host.isEmpty {
            return .launchRemoteShell(host: host)
        }
        if session.kind == .pi, session.pid > 0 {
            return .focusLocalWindow(pid: session.pid)
        }
        return nil
    }

    static func cardDismissAction(for session: CodingAgentSession) -> AgentCardAction? {
        if session.source == .triage {
            return .dismissTriage(pid: session.pid)
        }
        return nil
    }

    static func isWorking(kind: CodingAgentKind, lines: [String], giantLastLine: Bool = false) -> Bool {
        if giantLastLine { return true }
        switch kind {
        case .pi:
            return PiSessionTail.isWorking(lines: lines)
        case .codex:
            return CodexSessionTail.isWorking(lines: lines)
        }
    }

    static func piSessions(
        pids: [Int32],
        records: [CodingAgentStatusRecord],
        fallback: (Int32) -> (cwd: String?, working: Bool?)
    ) -> [CodingAgentSession] {
        pids.map { pid in
            if let record = records.first(where: { $0.pid == pid && $0.kind == .pi }) {
                return CodingAgentSession(
                    kind: .pi,
                    state: record.state,
                    label: sessionLabel(cwd: record.cwd, fallback: "PI.DEV"),
                    cwd: record.cwd,
                    pid: pid,
                    source: .report,
                    host: nil
                )
            }
            let info = fallback(pid)
            return CodingAgentSession(
                kind: .pi,
                state: info.working == true ? .working : .idle,
                label: sessionLabel(cwd: info.cwd, fallback: "PI.DEV"),
                cwd: info.cwd,
                pid: pid,
                source: .fallback,
                host: nil
            )
        }
    }

    static func codexSessions(
        processAlive: Bool,
        rollouts: [(working: Bool, label: String)]
    ) -> [CodingAgentSession] {
        guard processAlive else { return [] }
        if rollouts.isEmpty {
            return [CodingAgentSession(kind: .codex, state: .idle, label: "CODEX", cwd: nil, pid: 0, source: .codex, host: nil)]
        }
        return rollouts.map {
            CodingAgentSession(
                kind: .codex,
                state: $0.working ? .working : .idle,
                label: $0.label.isEmpty ? "CODEX" : $0.label,
                cwd: nil,
                pid: 0,
                source: .codex,
                host: nil
            )
        }
    }

    static func remoteSessions(host: String, recordLines: [String]) -> [CodingAgentSession] {
        recordLines.compactMap { line in
            guard let data = line.data(using: .utf8),
                let record = parseStatusRecord(pid: 0, json: data)
            else { return nil }
            let base = sessionLabel(cwd: record.cwd, fallback: record.kind.rawValue.uppercased())
            return CodingAgentSession(
                kind: record.kind,
                state: record.state,
                label: "\(host):\(base)",
                cwd: record.cwd,
                pid: 0,
                source: .remote,
                host: host
            )
        }
    }

    static let remoteFrameMarker = "---"

    static let triageFreshness: TimeInterval = 24 * 3600
    static let maxTriageCards = 4

    static func triagePlan(
        records: [String: CodingAgentStatusRecord],
        files: [String],
        processes: [CodingAgentProcess],
        now: Date
    ) -> (sessions: [CodingAgentSession], filesToDelete: [String]) {
        let livePidsByKind = Dictionary(grouping: processes, by: \.kind).mapValues { Set($0.map(\.pid)) }
        var candidates: [CodingAgentStatusRecord] = []
        var deletions: [String] = []
        for path in files {
            guard let record = records[path] else {
                deletions.append(path)
                continue
            }
            if livePidsByKind[record.kind]?.contains(record.pid) == true { continue }
            if record.kind == .pi, let updatedAt = record.updatedAt,
                updatedAt >= 0,
                now.timeIntervalSince1970 - Double(updatedAt) / 1000 <= triageFreshness
            {
                candidates.append(record)
            } else {
                deletions.append(path)
            }
        }
        let sessions = candidates
            .sorted { ($0.updatedAt ?? 0, $0.pid) > ($1.updatedAt ?? 0, $1.pid) }
            .prefix(maxTriageCards)
            .map {
                CodingAgentSession(
                    kind: .pi,
                    state: .needsTriage,
                    label: sessionLabel(cwd: $0.cwd, fallback: "PI.DEV"),
                    cwd: $0.cwd,
                    pid: $0.pid,
                    source: .triage,
                    host: nil
                )
            }
        return (Array(sessions), deletions)
    }

    static func remoteFrames(from stream: String) -> (frames: [[String]], remainder: String) {
        var frames: [[String]] = []
        var current: [String] = []
        var lastFrameEnd: String.Index?
        var index = stream.startIndex
        while index < stream.endIndex {
            guard let newline = stream[index...].firstIndex(of: "\n") else { break }
            let line = String(stream[index..<newline])
            if line == remoteFrameMarker {
                frames.append(current)
                current = []
                lastFrameEnd = stream.index(after: newline)
            } else {
                current.append(line)
            }
            index = stream.index(after: newline)
        }
        return (frames, String(stream[(lastFrameEnd ?? stream.startIndex)...]))
    }

    private static func identify(command: String) -> CodingAgentKind? {
        let tokens = command.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let executable = tokens.first else { return nil }
        let executableName = URL(fileURLWithPath: executable).lastPathComponent.lowercased()
        if executableName == "codex" { return .codex }
        if executableName == "pi" { return .pi }

        if ["node", "nodejs"].contains(executableName), tokens.count > 1 {
            let script = tokens[1]
            let scriptName = URL(fileURLWithPath: script).lastPathComponent.lowercased()
            if script.contains("pi-coding-agent") && (scriptName == "cli.js" || scriptName == "pi") {
                return .pi
            }
        }
        return nil
    }
}

enum PiSessionTail {
    static func isWorking(lines: [String]) -> Bool {
        for line in lines.reversed() {
            guard
                let data = line.data(using: .utf8),
                let entry = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                (entry["type"] as? String) == "message",
                let message = entry["message"] as? [String: Any],
                let role = message["role"] as? String
            else { continue }
            switch role {
            case "user", "toolResult", "compactionSummary":
                return true
            case "assistant":
                return (message["stopReason"] as? String) == "toolUse"
            case "bashExecution":
                return false
            default:
                continue
            }
        }
        return false
    }
}

enum CodexSessionTail {
    private static let idleEvents: Set<String> = [
        "task_complete",
        "turn_aborted",
        "thread_settings_applied",
        "exec_approval_requested",
        "patch_apply_approval_requested",
    ]

    static func isWorking(lines: [String]) -> Bool {
        for line in lines.reversed() {
            guard
                let data = line.data(using: .utf8),
                let entry = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            else { continue }
            switch entry["type"] as? String {
            case "event_msg":
                let payloadType = ((entry["payload"] as? [String: Any])?["type"] as? String) ?? ""
                return !idleEvents.contains(payloadType)
            case "turn_context", "response_item":
                return true
            default:
                continue
            }
        }
        return false
    }
}

final class CodingAgentMonitor {
    var onChange: (([CodingAgentSession]) -> Void)?

    private let remoteHosts: [String]

    init(remoteHosts: [String] = []) {
        self.remoteHosts = remoteHosts
    }

    private static let sessionFreshness: TimeInterval = 30 * 60
    private static let codexWorkingFreshness: TimeInterval = 3 * 60
    private static let codexCardWindow: TimeInterval = 10 * 60
    private static let tailBytes = 32 * 1024
    private static let giantTailBytes = 2 * 1024 * 1024
    private static let maxFilesPerKind = 8

    private var timer: Timer?
    private var running = false
    private var last: [CodingAgentSession] = []
    private var stopped = false
    private var fileWatchers: [String: DispatchSourceFileSystemObject] = [:]
    private var recordsDirWatcher: DispatchSourceFileSystemObject?
    private var eventRefresh: DispatchWorkItem?
    private static let discoveryInterval: TimeInterval = 15
    private static let eventDebounce: TimeInterval = 0.1

    func start() {
        stopped = false
        armRecordsDirWatcher()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: Self.discoveryInterval, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        for host in remoteHosts {
            spawnRemoteWatcher(host: host, attempt: 0)
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        stopped = true
        eventRefresh?.cancel()
        eventRefresh = nil
        cancelWatchers()
        remoteProcesses.values.forEach { $0.terminate() }
        remoteProcesses.removeAll()
    }

    private func scheduleEventRefresh() {
        guard !stopped else { return }
        eventRefresh?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.refresh() }
        eventRefresh = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.eventDebounce, execute: item)
    }

    func dismissTriage(pid: Int32) {
        let url = Self.recordsDir().appendingPathComponent("\(pid).json")
        DispatchQueue.global(qos: .utility).async { [weak self] in
            try? FileManager.default.removeItem(at: url)
            DispatchQueue.main.async { self?.scheduleEventRefresh() }
        }
    }

    static func watchPlan(current: [String], new: [String]) -> (cancel: [String], add: [String]) {
        let currentSet = Set(current)
        let newSet = Set(new)
        return (
            currentSet.subtracting(newSet).sorted(),
            newSet.subtracting(currentSet).sorted()
        )
    }

    private func cancelWatchers() {
        for source in fileWatchers.values { source.cancel() }
        fileWatchers.removeAll()
        recordsDirWatcher?.cancel()
        recordsDirWatcher = nil
    }

    private func armRecordsDirWatcher() {
        guard recordsDirWatcher == nil else { return }
        let fd = open(Self.recordsDir().path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            self?.scheduleEventRefresh()
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        recordsDirWatcher = source
    }

    private func armFileWatchers(paths: [String]) {
        let plan = Self.watchPlan(current: Array(fileWatchers.keys), new: paths)
        for path in plan.cancel {
            fileWatchers.removeValue(forKey: path)?.cancel()
        }
        for path in plan.add {
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .delete, .rename, .revoke],
                queue: .main
            )
            source.setEventHandler { [weak self] in
                self?.scheduleEventRefresh()
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            fileWatchers[path] = source
        }
    }

    private var remoteResults: [String: (sessions: [CodingAgentSession], fetchedAt: Date, connectionEndedAt: Date?)] = [:]
    private var remoteProcesses: [String: Process] = [:]

    private func refresh() {
        guard !running else { return }
        running = true
        let now = Date()
        let remoteSnapshot = remoteHosts.flatMap { host -> [CodingAgentSession] in
            guard let result = remoteResults[host],
                  Self.remoteFrameIsCurrent(
                      frameAt: result.fetchedAt,
                      connectionEndedAt: result.connectionEndedAt,
                      now: now
                  ) else { return [] }
            return result.sessions
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let psOutput = Self.captureProcessOutput(executable: "/bin/ps", arguments: ["-axo", "pid=,command="])
            let processes = CodingAgentDetection.parse(psOutput ?? "")
            let recordFiles = Self.statusRecordFiles()
            var watched: [URL] = recordFiles
            var recordsByPath: [String: CodingAgentStatusRecord] = [:]
            for url in recordFiles {
                if let record = Self.parseRecord(url) { recordsByPath[url.path] = record }
            }
            let reports = Array(recordsByPath.values)
            var triageSessions: [CodingAgentSession] = []
            if psOutput != nil {
                let plan = CodingAgentDetection.triagePlan(
                    records: recordsByPath,
                    files: recordFiles.map(\.path),
                    processes: processes,
                    now: Date()
                )
                for path in plan.filesToDelete {
                    try? FileManager.default.removeItem(atPath: path)
                }
                triageSessions = plan.sessions
            }

            let piPids = processes.filter { $0.kind == .pi }.map(\.pid).sorted()
            let codexAlive = processes.contains { $0.kind == .codex }
            var sessions: [CodingAgentSession] = []
            if !piPids.isEmpty {
                sessions.append(contentsOf: CodingAgentDetection.piSessions(
                    pids: piPids,
                    records: reports,
                    fallback: { pid in
                        let cwd = Self.processCwd(pid)
                        var tailsRead: [URL] = []
                        let working = cwd.flatMap { Self.piTailWorking(cwd: $0, filesRead: &tailsRead) }
                        watched.append(contentsOf: tailsRead)
                        return (cwd, working)
                    }
                ))
            }
            sessions.append(contentsOf: CodingAgentDetection.codexSessions(
                processAlive: codexAlive,
                rollouts: Self.codexRollouts(filesRead: &watched)
            ))
            sessions.append(contentsOf: remoteSnapshot)
            sessions.append(contentsOf: triageSessions)

            DispatchQueue.main.async {
                guard let self else { return }
                self.running = false
                self.armRecordsDirWatcher()
                let paths = watched.map(\.path)
                guard sessions != self.last else {
                    self.armFileWatchers(paths: paths)
                    return
                }
                self.last = sessions
                self.onChange?(sessions)
                self.armFileWatchers(paths: paths)
            }
        }
    }

    private static func captureProcessOutput(executable: String, arguments: [String]) -> String? {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            return task.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
        } catch {
            return nil
        }
    }

    private static let remoteGrace: TimeInterval = 90

    static func remoteFrameIsCurrent(frameAt: Date, connectionEndedAt: Date?, now: Date) -> Bool {
        guard let connectionEndedAt else { return true }
        return now.timeIntervalSince(max(frameAt, connectionEndedAt)) < remoteGrace
    }

    private static let remoteReconnectCap: TimeInterval = 30

    private static let remoteLoopScript = """
    d="$HOME/.local/state/mac-overflow-overview/agents"
    last=""
    while true; do
      cur=""
      if [ -d "$d" ]; then
        cur=$(find "$d" -maxdepth 1 -name '*.json' -exec sh -c 'for f; do pid=${f##*/}; pid=${pid%.json}; kill -0 "$pid" 2>/dev/null || continue; cat "$f"; done' sh {} +)
      fi
      if [ "$cur" != "$last" ]; then
        last=$cur
        printf '%s\n---\n' "$cur"
      fi
      sleep 1
    done
    """

    private func spawnRemoteWatcher(host: String, attempt: Int) {
        guard !stopped else { return }
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        task.arguments = [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=5",
            "-o", "ServerAliveInterval=10",
            "-o", "ServerAliveCountMax=3",
            host,
            Self.remoteLoopScript,
        ]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        var buffer = ""
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            buffer += String(decoding: data, as: UTF8.self)
            let (frames, remainder) = CodingAgentDetection.remoteFrames(from: buffer)
            buffer = remainder
            guard let latest = frames.last else { return }
            DispatchQueue.main.async {
                guard let self, !self.stopped else { return }
                self.remoteResults[host] = (
                    sessions: CodingAgentDetection.remoteSessions(host: host, recordLines: latest),
                    fetchedAt: Date(),
                    connectionEndedAt: nil
                )
                self.refresh()
            }
        }
        task.terminationHandler = { [weak self] _ in
            pipe.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                guard let self else { return }
                self.remoteProcesses[host] = nil
                if var result = self.remoteResults[host], result.connectionEndedAt == nil {
                    result.connectionEndedAt = Date()
                    self.remoteResults[host] = result
                }
                guard !self.stopped else { return }
                let delay = min(pow(2, Double(attempt)), Self.remoteReconnectCap)
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, !self.stopped, self.remoteProcesses[host] == nil else { return }
                    self.spawnRemoteWatcher(host: host, attempt: attempt + 1)
                }
            }
        }
        do {
            try task.run()
            remoteProcesses[host] = task
        } catch {
            let delay = min(pow(2, Double(attempt)), Self.remoteReconnectCap)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, !self.stopped, self.remoteProcesses[host] == nil else { return }
                self.spawnRemoteWatcher(host: host, attempt: attempt + 1)
            }
        }
    }

    private static func recordsDir() -> URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".local/state/mac-overflow-overview/agents")
    }

    private static func statusRecordFiles() -> [URL] {
        let dir = recordsDir()
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }
        return files.filter { $0.pathExtension == "json" }
    }

    private static func parseRecord(_ url: URL) -> CodingAgentStatusRecord? {
        guard let pid = Int32(url.deletingPathExtension().lastPathComponent) else { return nil }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return CodingAgentDetection.parseStatusRecord(pid: pid, json: data)
    }

    private static func processCwd(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let result = proc_pidinfo(
            pid,
            PROC_PIDVNODEPATHINFO,
            0,
            &info,
            Int32(MemoryLayout<proc_vnodepathinfo>.size)
        )
        guard result > 0 else { return nil }
        return withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            let bytes = raw.prefix(while: { $0 != 0 })
            return String(bytes: bytes, encoding: .utf8)
        }
    }

    private static func sessionsRoot() -> URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".pi/agent/sessions")
    }

    private static func codexRoot() -> URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex/sessions")
    }

    private static func piSessionDirName(cwd: String) -> String {
        "-" + cwd.replacingOccurrences(of: "/", with: "-") + "--"
    }

    private static func piTailWorking(cwd: String, filesRead: inout [URL]) -> Bool? {
        let dir = sessionsRoot().appendingPathComponent(piSessionDirName(cwd: cwd))
        let cutoff = Date().addingTimeInterval(-sessionFreshness)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return nil }
        let newest = files
            .filter { $0.pathExtension == "jsonl" }
            .compactMap { url -> (Date, URL)? in
                guard
                    let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                        .contentModificationDate
                else { return nil }
                return modified > cutoff ? (modified, url) : nil
            }
            .sorted { $0.0 > $1.0 }
            .first
        guard let (_, url) = newest else { return nil }
        filesRead.append(url)
        guard let tail = readTail(of: url) else { return nil }
        return CodingAgentDetection.isWorking(kind: .pi, lines: tail.lines, giantLastLine: tail.giantLastLine)
    }

    private static func codexRollouts(filesRead: inout [URL]) -> [(working: Bool, label: String)] {
        let now = Date()
        let cardCutoff = now.addingTimeInterval(-codexCardWindow)
        let workingCutoff = now.addingTimeInterval(-codexWorkingFreshness)
        guard let files = FileManager.default
            .enumerator(at: codexRoot(), includingPropertiesForKeys: [.contentModificationDateKey])?
            .allObjects as? [URL]
        else { return [] }
        return files
            .filter { $0.pathExtension == "jsonl" }
            .compactMap { url -> (Date, URL)? in
                guard
                    let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                        .contentModificationDate
                else { return nil }
                return modified > cardCutoff ? (modified, url) : nil
            }
            .sorted { $0.0 > $1.0 }
            .prefix(maxFilesPerKind)
            .compactMap { _, url -> (Bool, String)? in
                filesRead.append(url)
                guard let tail = readTail(of: url) else { return nil }
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast
                let tailWorking = CodingAgentDetection.isWorking(
                    kind: .codex,
                    lines: tail.lines,
                    giantLastLine: tail.giantLastLine
                )
                let working = tailWorking && modified > workingCutoff
                return (working, Self.rolloutLabel(url))
            }
    }

    private static func rolloutLabel(_ url: URL) -> String {
        guard
            let handle = try? FileHandle(forReadingFrom: url),
            let data = try? handle.read(upToCount: 4096)
        else { return "" }
        try? handle.close()
        let text = String(decoding: data, as: UTF8.self)
        guard let newline = text.firstIndex(of: "\n") else { return "" }
        let firstLine = String(text[..<newline])
        guard
            let lineData = firstLine.data(using: .utf8),
            let entry = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any],
            (entry["type"] as? String) == "session_meta",
            let payload = entry["payload"] as? [String: Any],
            let cwd = payload["cwd"] as? String
        else { return "" }
        return CodingAgentDetection.sessionLabel(cwd: cwd, fallback: "")
    }

    private static func readTail(of url: URL) -> (lines: [String], giantLastLine: Bool)? {
        guard let first = readTailChunk(of: url, bytes: tailBytes) else { return nil }
        if !first.lines.isEmpty { return (first.lines, false) }
        if !first.startsMidLine { return ([], true) }
        guard let widened = readTailChunk(of: url, bytes: giantTailBytes) else { return nil }
        return (widened.lines, widened.lines.isEmpty)
    }

    private static func readTailChunk(of url: URL, bytes: Int) -> (lines: [String], startsMidLine: Bool)? {
        guard
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            let size = (attributes[.size] as? NSNumber)?.uint64Value,
            let handle = try? FileHandle(forReadingFrom: url)
        else { return nil }
        defer { try? handle.close() }
        let chunk = Int(min(size, UInt64(bytes)))
        if size > UInt64(chunk) {
            try? handle.seek(toOffset: size - UInt64(chunk))
        }
        guard let data = try? handle.read(upToCount: chunk) else { return nil }
        let startsMidLine = size > UInt64(chunk)
        return (completeLines(in: String(decoding: data, as: UTF8.self), startsMidLine: startsMidLine), startsMidLine)
    }

    static func completeLines(in tail: String, startsMidLine: Bool) -> [String] {
        var text = tail
        if startsMidLine {
            guard let newline = text.firstIndex(of: "\n") else { return [] }
            text = String(text[text.index(after: newline)...])
        }
        if !text.hasSuffix("\n") {
            guard let lastNewline = text.lastIndex(of: "\n") else { return [] }
            text = String(text[...lastNewline])
        }
        return text.split(separator: "\n").map(String.init)
    }
}

enum KittyJumpPlan: Equatable {
    case remoteControl([String])
    case spawnKitty(arguments: [String], cwd: String?)
}

enum KittyJump {
    static let socket = "unix:/tmp/mykitty"

    static func kittyCandidates() -> [String] {
        [
            "/etc/profiles/per-user/\(NSUserName())/bin/kitty",
            "/opt/homebrew/bin/kitty",
            "/usr/local/bin/kitty",
        ]
    }

    static let lsArguments = ["@", "--to", socket, "ls"]

    static func focusArguments(windowId: Int64) -> [String] {
        ["@", "--to", socket, "focus-window", "--match", "id:\(windowId)"]
    }

    static func launchedWindowId(from output: Data) -> Int64? {
        Int64(String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func workdirPlan(socketAvailable: Bool, cwd: String?) -> KittyJumpPlan {
        if socketAvailable {
            var arguments = ["@", "--to", socket, "launch", "--type=window"]
            if let cwd, !cwd.isEmpty {
                arguments += ["--cwd", cwd]
            }
            return .remoteControl(arguments)
        }
        guard let cwd, !cwd.isEmpty else { return .spawnKitty(arguments: [], cwd: nil) }
        return .spawnKitty(arguments: ["--directory", cwd], cwd: cwd)
    }

    static func remotePlan(socketAvailable: Bool, host: String) -> KittyJumpPlan {
        if socketAvailable {
            return .remoteControl(["@", "--to", socket, "launch", "--type=window", "ssh", host])
        }
        return .spawnKitty(arguments: ["ssh", host], cwd: nil)
    }

    static func windowId(containingPid pid: Int32, lsOutput: Data) -> Int64? {
        guard let root = (try? JSONSerialization.jsonObject(with: lsOutput)) as? [[String: Any]] else {
            return nil
        }
        for osWindow in root {
            let tabs = (osWindow["tabs"] as? [[String: Any]]) ?? []
            for tab in tabs {
                let windows = (tab["windows"] as? [[String: Any]]) ?? []
                for window in windows {
                    guard let id = (window["id"] as? NSNumber)?.int64Value else { continue }
                    let processes = (window["foreground_processes"] as? [[String: Any]]) ?? []
                    if processes.contains(where: { ($0["pid"] as? NSNumber)?.int32Value == pid }) {
                        return id
                    }
                }
            }
        }
        return nil
    }

    static func focusWindow(pid: Int32) {
        runOffMain { kitty in
            guard
                let ls = Self.capture(kitty, Self.lsArguments),
                let windowId = Self.windowId(containingPid: pid, lsOutput: ls)
            else { return }
            _ = Self.capture(kitty, Self.focusArguments(windowId: windowId))
            Self.activateKittyApp()
        }
    }

    static func launchRemoteShell(host: String) {
        runOffMain { kitty in
            switch Self.remotePlan(socketAvailable: Self.socketAlive(kitty), host: host) {
            case .remoteControl(let arguments):
                guard Self.capture(kitty, arguments) != nil else { return }
            case .spawnKitty(let arguments, let cwd):
                Self.spawnKittyProcess(kitty, arguments, cwd: cwd)
            }
            Self.activateKittyApp()
        }
    }

    static func launchWorkdir(cwd: String?) {
        runOffMain { kitty in
            switch Self.workdirPlan(socketAvailable: Self.socketAlive(kitty), cwd: cwd) {
            case .remoteControl(let arguments):
                guard let output = Self.capture(kitty, arguments),
                    let windowId = Self.launchedWindowId(from: output)
                else { return }
                _ = Self.capture(kitty, Self.focusArguments(windowId: windowId))
            case .spawnKitty(let arguments, let cwd):
                Self.spawnKittyProcess(kitty, arguments, cwd: cwd)
            }
            Self.activateKittyApp()
        }
    }

    private static func runOffMain(_ body: @escaping (String) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            for kitty in kittyCandidates() where FileManager.default.isExecutableFile(atPath: kitty) {
                body(kitty)
                return
            }
        }
    }

    private static func socketAlive(_ kitty: String) -> Bool {
        capture(kitty, lsArguments) != nil
    }

    private static func spawnKittyProcess(_ kitty: String, _ arguments: [String], cwd: String?) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: kitty)
        task.arguments = arguments
        if let cwd {
            task.currentDirectoryURL = URL(fileURLWithPath: cwd)
        }
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try? task.run()
    }

    private static func activateKittyApp() {
        DispatchQueue.main.async {
            if activateKittyOnce() { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                _ = activateKittyOnce()
            }
        }
    }

    private static func activateKittyOnce() -> Bool {
        let apps = NSWorkspace.shared.runningApplications
        let app = apps.first { $0.bundleIdentifier == "net.kovidgoyal.kitty" }
            ?? apps.first { $0.localizedName == "kitty" }
        return app?.activate(options: [.activateAllWindows]) == true
    }

    private static func capture(_ executable: String, _ arguments: [String]) -> Data? {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return nil }
        return data
    }
}
