import AppKit
import Foundation
import OverflowKit
import OverflowSelfTests

extension Feature: PluginSelfTests {
    public static let selfTests: [SelfTestSuite] = [
        { test in codingAgentRules(&test) },
        { test in attentionInboxRules(&test) },
        { test in attentionCardActionRules(&test) },
        { test in codexIconRule(&test) },
        { test in agentMonitorSettingsRules(&test) },
        { test in piIntegrationFormatRules(&test) },
        { test in agentMonitorFeatureRules(&test) },
    ]
}

private func codingAgentRules(_ test: inout SelfTest) {
    let fixture = """
     101 /nix/store/node/bin/node /nix/store/pi-coding-agent/bin/cli.js
     102 /Users/me/.local/bin/pi --model test
     201 /opt/homebrew/bin/codex
     301 /usr/bin/rg codex
     302 /bin/zsh -c echo pi
    """
    let processes = CodingAgentDetection.parse(fixture)
    test.check(processes.count == 3, "agent detector finds Pi/Codex executables without prompt substring false positives")
    test.check(CodingAgentDetection.parse("").isEmpty, "unavailable process data safely renders no agent cards")

    let records: [CodingAgentStatusRecord] = [
        CodingAgentStatusRecord(pid: 101, kind: .pi, state: .working, cwd: "/Users/me/github/dotfiles", updatedAt: 1788528122266),
        CodingAgentStatusRecord(pid: 102, kind: .pi, state: .idle, cwd: "/Users/me/github/playground", updatedAt: 1788528122266),
    ]
    let piCards = CodingAgentDetection.piSessions(
        pids: [101, 102],
        records: records,
        fallback: { pid in (cwd: "/Users/me/fallback", working: pid == 101) }
    )
    test.check(
        piCards == [
            CodingAgentSession(kind: .pi, state: .working, label: "dotfiles", cwd: "/Users/me/github/dotfiles", pid: 101, source: .report, host: nil),
            CodingAgentSession(kind: .pi, state: .idle, label: "playground", cwd: "/Users/me/github/playground", pid: 102, source: .report, host: nil),
        ],
        "each live pi pid renders its own card with its own state and cwd-basename label"
    )
    test.check(
        CodingAgentDetection.piSessions(
            pids: [101],
            records: [],
            fallback: { _ in (cwd: "/Users/me/github/dotfiles", working: true) }
        ) == [CodingAgentSession(kind: .pi, state: .working, label: "dotfiles", cwd: "/Users/me/github/dotfiles", pid: 101, source: .fallback, host: nil)],
        "record-less pids fall back to the cwd-attributed session tail"
    )
    test.check(
        CodingAgentDetection.piSessions(
            pids: [101],
            records: [],
            fallback: { _ in (cwd: nil, working: nil) }
        ) == [CodingAgentSession(kind: .pi, state: .idle, label: "PI.DEV", cwd: nil, pid: 101, source: .fallback, host: nil)],
        "unknown cwd renders the kind fallback label and idle"
    )
    test.check(
        CodingAgentDetection.sessionLabel(cwd: "/", fallback: "PI.DEV") == "PI.DEV"
            && CodingAgentDetection.sessionLabel(cwd: nil, fallback: "CODEX") == "CODEX"
            && CodingAgentDetection.sessionLabel(cwd: "/Users/me/x", fallback: "F") == "x",
        "labels derive from the cwd basename with fallbacks for root/nil"
    )

    test.check(
        CodingAgentDetection.codexSessions(processAlive: false, rollouts: [(true, "dotfiles")]).isEmpty,
        "codex cards require a live codex process"
    )
    test.check(
        CodingAgentDetection.codexSessions(processAlive: true, rollouts: [])
            == [CodingAgentSession(kind: .codex, state: .idle, label: "CODEX", cwd: nil, pid: 0, source: .codex, host: nil)],
        "a live codex without rollouts yet renders one idle card"
    )
    test.check(
        CodingAgentDetection.codexSessions(processAlive: true, rollouts: [(true, "dotfiles"), (false, "")])
            == [
                CodingAgentSession(kind: .codex, state: .working, label: "dotfiles", cwd: nil, pid: 0, source: .codex, host: nil),
                CodingAgentSession(kind: .codex, state: .idle, label: "CODEX", cwd: nil, pid: 0, source: .codex, host: nil),
            ],
        "each fresh rollout renders its own card; label-less rollouts use the fallback"
    )

    test.check(
        CodingAgentDetection.remoteSessions(
            host: "buildbox",
            recordLines: [
                "{\"agent\":\"pi\",\"state\":\"working\",\"cwd\":\"/home/me/github/playground\"}",
                "{\"agent\":\"pi\",\"state\":\"idle\"}",
                "not json",
            ]
        ) == [
            CodingAgentSession(kind: .pi, state: .working, label: "buildbox:playground", cwd: "/home/me/github/playground", pid: 0, source: .remote, host: "buildbox"),
            CodingAgentSession(kind: .pi, state: .idle, label: "buildbox:PI", cwd: nil, pid: 0, source: .remote, host: "buildbox"),
        ],
        "remote records render host-prefixed cards; unparseable lines are skipped"
    )

    test.check(
        CodingAgentDetection.remoteFrames(from: "a\n---\n").frames == [["a"]]
            && CodingAgentDetection.remoteFrames(from: "a\n---\n").remainder == "",
        "a complete frame extracts with no remainder"
    )
    test.check(
        CodingAgentDetection.remoteFrames(from: "\n---\n").frames == [[""]],
        "an empty snapshot (all sessions gone) is a complete frame, not a wait"
    )
    test.check(
        CodingAgentDetection.remoteFrames(from: "x\n---\ny\nz\n").frames == [["x"]]
            && CodingAgentDetection.remoteFrames(from: "x\n---\ny\nz\n").remainder == "y\nz\n",
        "lines after the last marker stay buffered for the next frame"
    )
    test.check(
        CodingAgentDetection.remoteFrames(from: "partial-without-newline").frames.isEmpty
            && CodingAgentDetection.remoteFrames(from: "partial-without-newline").remainder == "partial-without-newline",
        "a partial line never yields a frame"
    )
    test.check(
        CodingAgentDetection.remoteFrames(from: "r1\nr2\n---\nr3\n---\n").frames == [["r1", "r2"], ["r3"]],
        "multiple frames in one chunk parse in order"
    )

    let remoteCard = CodingAgentSession(
        kind: .pi, state: .needsInfo, label: "buildbox:PI", cwd: nil, pid: 0, source: .remote, host: "buildbox"
    )
    func remoteCards(frameAt: Date, connectionEndedAt: Date?, now: Date) -> [CodingAgentSession] {
        CodingAgentMonitor.remoteFrameIsCurrent(
            frameAt: frameAt,
            connectionEndedAt: connectionEndedAt,
            now: now
        ) ? [remoteCard] : []
    }
    let frameTime = Date(timeIntervalSince1970: 1_800_000_000)
    test.check(
        remoteCards(frameAt: frameTime, connectionEndedAt: nil, now: frameTime.addingTimeInterval(30)) == [remoteCard],
        "a fresh frame on a live connection renders the remote card"
    )
    test.check(
        remoteCards(frameAt: frameTime, connectionEndedAt: nil, now: frameTime.addingTimeInterval(600)) == [remoteCard],
        "a remote session that waits for you keeps its card however long its connection stays live"
    )
    test.check(
        remoteCards(
            frameAt: frameTime,
            connectionEndedAt: frameTime.addingTimeInterval(480),
            now: frameTime.addingTimeInterval(600)
        ).isEmpty,
        "a card disappears once its connection has been down longer than the grace window"
    )
    test.check(
        remoteCards(
            frameAt: frameTime,
            connectionEndedAt: frameTime.addingTimeInterval(25),
            now: frameTime.addingTimeInterval(30)
        ) == [remoteCard],
        "a connection that just dropped keeps the card for the grace window"
    )
    test.check(
        remoteCards(
            frameAt: frameTime,
            connectionEndedAt: frameTime.addingTimeInterval(570),
            now: frameTime.addingTimeInterval(600)
        ) == [remoteCard],
        "the grace window counts from the connection's end, not from the frame's arrival"
    )

    func piLine(_ role: String, stopReason: String? = nil) -> String {
        var message: [String: Any] = ["role": role]
        if let stopReason { message["stopReason"] = stopReason }
        let entry: [String: Any] = ["type": "message", "message": message]
        let data = try! JSONSerialization.data(withJSONObject: entry)
        return String(decoding: data, as: UTF8.self)
    }
    let piHeader = #"{"type":"session","version":3,"cwd":"/Users/me"}"#
    test.check(
        PiSessionTail.isWorking(lines: [piHeader, piLine("user")]),
        "a submitted user message means the model call is in flight (thinking phase writes nothing)"
    )
    test.check(
        PiSessionTail.isWorking(lines: [piLine("assistant", stopReason: "toolUse")]),
        "an assistant message that stopped on a tool call means tools are running"
    )
    test.check(
        PiSessionTail.isWorking(lines: [piLine("toolResult")]),
        "a tool result means the next model call is pending"
    )
    test.check(
        !PiSessionTail.isWorking(lines: [piLine("assistant", stopReason: "stop"), "{\"type\":\"model_change\"}"]),
        "post-turn settings entries are skipped so the settled turn decides"
    )
    for settled in ["stop", "length", "error", "aborted"] {
        test.check(
            !PiSessionTail.isWorking(lines: [piLine("user"), piLine("assistant", stopReason: settled)]),
            "pi tail ending on assistant stopReason=\(settled) is idle"
        )
    }
    test.check(
        !PiSessionTail.isWorking(lines: [piLine("assistant", stopReason: "stop"), "{\"type\":\"message\",\"message\":{\"role\":\"custom\",\"customType\":\"voice-notify\"}}"]),
        "extension custom messages written after a turn do not resurrect working"
    )
    test.check(
        !PiSessionTail.isWorking(lines: [piLine("bashExecution")]),
        "a user `!` shell execution does not run the agent loop"
    )
    test.check(
        PiSessionTail.isWorking(lines: [piLine("compactionSummary")]),
        "auto-compaction retries continue the run"
    )
    test.check(
        !PiSessionTail.isWorking(lines: [piHeader]),
        "a session with no messages yet is idle"
    )

    func codexLine(_ payloadType: String) -> String {
        let entry: [String: Any] = ["type": "event_msg", "payload": ["type": payloadType]]
        let data = try! JSONSerialization.data(withJSONObject: entry)
        return String(decoding: data, as: UTF8.self)
    }
    test.check(
        CodexSessionTail.isWorking(lines: [codexLine("task_started")]),
        "task_started opens a codex turn"
    )
    test.check(
        CodexSessionTail.isWorking(lines: [codexLine("task_started"), codexLine("token_count")]),
        "mid-turn token_count keeps the turn marked working"
    )
    test.check(
        CodexSessionTail.isWorking(lines: ["{\"type\":\"turn_context\"}"]),
        "a persisted turn_context row means a turn began"
    )
    for settled in ["task_complete", "turn_aborted"] {
        test.check(
            !CodexSessionTail.isWorking(lines: [codexLine("task_started"), codexLine(settled)]),
            "codex tail ending on \(settled) is idle"
        )
    }
    test.check(
        !CodexSessionTail.isWorking(lines: [codexLine("thread_settings_applied")]),
        "a freshly booted codex waiting at the prompt is idle"
    )
    test.check(
        !CodexSessionTail.isWorking(lines: ["{\"type\":\"session_meta\"}"]),
        "session metadata alone is idle"
    )

    test.check(
        CodingAgentMonitor.completeLines(in: "{\"cut\":1", startsMidLine: true) == []
            && CodingAgentMonitor.completeLines(in: "", startsMidLine: false) == [],
        "a chunk with no line boundary yields no complete lines"
    )
    test.check(
        CodingAgentMonitor.completeLines(
            in: "rtial\n{\"a\":1}\n{\"b\":2}\n{\"mid\":",
            startsMidLine: true
        ) == ["{\"a\":1}", "{\"b\":2}"],
        "leading partial (file larger than the read window) and trailing mid-append lines are dropped"
    )

    do {
        let rotation = CodingAgentMonitor.watchPlan(
            current: ["/a", "/b"],
            new: ["/b", "/c"]
        )
        test.check(
            rotation.cancel == ["/a"] && rotation.add == ["/c"],
            "session rotation cancels retired files and arms new ones only"
        )
        let dup = CodingAgentMonitor.watchPlan(
            current: ["/a", "/a"],
            new: ["/a"]
        )
        test.check(
            dup.cancel.isEmpty && dup.add.isEmpty,
            "duplicate paths collapse instead of double-arming watchers"
        )
        let drained = CodingAgentMonitor.watchPlan(
            current: ["/a", "/b"],
            new: []
        )
        test.check(
            drained.cancel.sorted() == ["/a", "/b"] && drained.add.isEmpty,
            "a refresh that reads nothing cancels every file watcher"
        )
    }
    test.check(
        CodingAgentDetection.isWorking(kind: .pi, lines: [], giantLastLine: true),
        "a last line too large for the read window (pasted-image message) reads as working"
    )

    func recordData(_ agent: String, _ state: String, cwd: String? = nil) -> Data {
        var object: [String: Any] = ["agent": agent, "state": state, "updatedAt": 1788528122266]
        if let cwd { object["cwd"] = cwd }
        return try! JSONSerialization.data(withJSONObject: object)
    }
    test.check(
        CodingAgentDetection.parseStatusRecord(pid: 42, json: recordData("pi", "working", cwd: "/Users/me/github/dotfiles"))
            == CodingAgentStatusRecord(pid: 42, kind: .pi, state: .working, cwd: "/Users/me/github/dotfiles", updatedAt: 1788528122266),
        "the pi integration's record parses with its cwd"
    )
    test.check(
        CodingAgentDetection.parseStatusRecord(pid: 42, json: recordData("pi", "idle"))
            == CodingAgentStatusRecord(pid: 42, kind: .pi, state: .idle, cwd: nil, updatedAt: 1788528122266),
        "an idle report without cwd parses"
    )
    test.check(
        CodingAgentDetection.parseStatusRecord(pid: 42, json: Data("not json".utf8)) == nil
            && CodingAgentDetection.parseStatusRecord(pid: 42, json: recordData("claude", "working")) == nil
            && CodingAgentDetection.parseStatusRecord(pid: 42, json: Data("{\"agent\":\"pi\"}".utf8)) == nil,
        "unparseable, unknown-agent, and stateless records are ignored"
    )
}

private func attentionInboxRules(_ test: inout SelfTest) {
    func recordData(_ agent: String, _ state: String, cwd: String? = nil) -> Data {
        var object: [String: Any] = ["agent": agent, "state": state, "updatedAt": 1788528122266]
        if let cwd { object["cwd"] = cwd }
        return try! JSONSerialization.data(withJSONObject: object)
    }

    test.check(
        CodingAgentDetection.parseStatusRecord(pid: 42, json: recordData("pi", "needs-info", cwd: "/a/b"))?.state == .needsInfo
            && CodingAgentDetection.parseStatusRecord(pid: 42, json: recordData("pi", "ready-for-human"))?.state == .readyForHuman,
        "attention vocabulary parses into needsInfo and readyForHuman"
    )
    test.check(
        CodingAgentDetection.parseStatusRecord(pid: 42, json: recordData("pi", "some-future-state"))?.state == .idle,
        "unknown state strings still parse as idle (old records and remote hosts)"
    )
    test.check(
        CodingAgentDetection.parseStatusRecord(pid: 42, json: recordData("pi", "needs-info"))?.updatedAt == 1788528122266,
        "updatedAt (epoch ms) parses for the crash-freshness decision"
    )
    test.check(
        CodingAgentSession(kind: .pi, state: .needsInfo, label: "x", cwd: nil, pid: 1, source: .report, host: nil).stateText == "needs-info"
            && CodingAgentSession(kind: .pi, state: .readyForHuman, label: "x", cwd: nil, pid: 1, source: .report, host: nil).stateText == "ready-for-human"
            && CodingAgentSession(kind: .pi, state: .needsTriage, label: "x", cwd: nil, pid: 1, source: .triage, host: nil).stateText == "needs-triage"
            && CodingAgentSession(kind: .pi, state: .working, label: "x", cwd: nil, pid: 1, source: .report, host: nil).stateText == "working",
        "stateText round-trips the record vocabulary"
    )

    let nowMs: Int64 = 1_788_528_200_000
    let now = Date(timeIntervalSince1970: Double(nowMs) / 1000)
    func triageRecord(_ pid: Int32, ageSeconds: Int64?, kind: CodingAgentKind = .pi) -> CodingAgentStatusRecord {
        CodingAgentStatusRecord(
            pid: pid,
            kind: kind,
            state: .idle,
            cwd: "/Users/me/github/dotfiles",
            updatedAt: ageSeconds.map { nowMs - $0 * 1000 }
        )
    }
    test.check(
        CodingAgentDetection.triagePlan(
            records: ["/r/101.json": triageRecord(101, ageSeconds: 3600)],
            files: ["/r/101.json"],
            processes: [],
            now: now
        )
            == (
                [CodingAgentSession(kind: .pi, state: .needsTriage, label: "dotfiles", cwd: "/Users/me/github/dotfiles", pid: 101, source: .triage, host: nil)],
                [] as [String]
            ),
        "a fresh crashed pi record becomes a needs-triage card carrying its full cwd (not just the basename label)"
    )
    test.check(
        CodingAgentDetection.triagePlan(
            records: [
                "/r/102.json": triageRecord(102, ageSeconds: 25 * 3600),
                "/r/103.json": triageRecord(103, ageSeconds: nil),
                "/r/104.json": triageRecord(104, ageSeconds: 60, kind: .codex),
            ],
            files: ["/r/102.json", "/r/103.json", "/r/104.json"],
            processes: [],
            now: now
        ).sessions.isEmpty,
        "stale, updatedAt-less, and non-pi orphans never become cards"
    )
    test.check(
        CodingAgentDetection.triagePlan(
            records: [
                "/r/102.json": triageRecord(102, ageSeconds: 25 * 3600),
                "/r/103.json": triageRecord(103, ageSeconds: nil),
                "/r/104.json": triageRecord(104, ageSeconds: 60, kind: .codex),
            ],
            files: ["/r/102.json", "/r/103.json", "/r/104.json"],
            processes: [],
            now: now
        ).filesToDelete == ["/r/102.json", "/r/103.json", "/r/104.json"],
        "stale, updatedAt-less, and non-pi orphans are deleted like the old sweep"
    )
    test.check(
        CodingAgentDetection.triagePlan(
            records: ["/r/900.json": triageRecord(900, ageSeconds: 60)],
            files: ["/r/900.json"],
            processes: [CodingAgentProcess(pid: 900, kind: .pi)],
            now: now
        ) == ([], [] as [String]),
        "a record whose pid is still live is neither a card nor swept"
    )
    test.check(
        CodingAgentDetection.triagePlan(
            records: [:],
            files: ["/r/broken.json"],
            processes: [],
            now: now
        ).filesToDelete == ["/r/broken.json"],
        "unparseable records are still deleted"
    )
    do {
        var records: [String: CodingAgentStatusRecord] = [:]
        var files: [String] = []
        for pid in 1...6 {
            let path = "/r/\(pid).json"
            records[path] = triageRecord(Int32(pid), ageSeconds: Int64(7 - pid) * 60)
            files.append(path)
        }
        let capped = CodingAgentDetection.triagePlan(records: records, files: files, processes: [], now: now)
        test.check(
            capped.sessions.map(\.pid) == [6, 5, 4, 3]
                && capped.sessions.allSatisfy { $0.state == .needsTriage && $0.source == .triage }
                && capped.filesToDelete.isEmpty,
            "triage cards cap at the newest 4; beyond-cap files linger for dismissal rotation"
        )
    }

    func session(_ state: CodingAgentState, _ source: CodingAgentSource, kind: CodingAgentKind = .pi) -> CodingAgentSession {
        CodingAgentSession(kind: kind, state: state, label: "x", cwd: nil, pid: 1, source: source, host: source == .remote ? "h" : nil)
    }
    test.check(
        CodingAgentDetection.isCardVisible(session(.needsInfo, .report))
            && CodingAgentDetection.isCardVisible(session(.readyForHuman, .report))
            && CodingAgentDetection.isCardVisible(session(.needsInfo, .remote))
            && CodingAgentDetection.isCardVisible(session(.readyForHuman, .remote))
            && CodingAgentDetection.isCardVisible(session(.needsTriage, .triage)),
        "attention states draw cards from report, remote, and triage sources"
    )
    test.check(
        !CodingAgentDetection.isCardVisible(session(.working, .report))
            && !CodingAgentDetection.isCardVisible(session(.idle, .report))
            && !CodingAgentDetection.isCardVisible(session(.working, .remote))
            && !CodingAgentDetection.isCardVisible(session(.idle, .remote)),
        "healthy working and idle sessions never draw"
    )
    test.check(
        !CodingAgentDetection.isCardVisible(session(.idle, .fallback))
            && !CodingAgentDetection.isCardVisible(session(.working, .fallback)),
        "fallback-detected sessions make no claim on the human's attention"
    )
    test.check(
        CodingAgentDetection.isCardVisible(session(.idle, .codex, kind: .codex))
            && !CodingAgentDetection.isCardVisible(session(.working, .codex, kind: .codex)),
        "codex keeps a card only while idle — idle means waiting for you"
    )
    test.check(
        CodingAgentDetection.statusPillText(for: .needsInfo) == "NEEDS INFO"
            && CodingAgentDetection.statusPillText(for: .readyForHuman) == "READY"
            && CodingAgentDetection.statusPillText(for: .needsTriage) == "CRASHED"
            && CodingAgentDetection.statusPillText(for: .idle) == "IDLE",
        "pill labels stay short enough for the 178pt card"
    )
}

private func attentionCardActionRules(_ test: inout SelfTest) {
    let live = CodingAgentSession(kind: .pi, state: .needsInfo, label: "x", cwd: nil, pid: 321, source: .report, host: nil)
    let crash = CodingAgentSession(kind: .pi, state: .needsTriage, label: "dotfiles", cwd: "/Users/me/github/dotfiles", pid: 555, source: .triage, host: nil)
    let quiet = CodingAgentSession(kind: .pi, state: .working, label: "x", cwd: nil, pid: 1, source: .report, host: nil)
    func card(_ sessions: [CodingAgentSession]) -> AgentCardsItem {
        let item = AgentCardsItem()
        item.sessions = sessions
        item.frame = NSRect(x: 0, y: 0, width: item.extent, height: 57)
        return item
    }
    func hit(_ item: AgentCardsItem, _ button: BarPress = .left, at point: NSPoint) -> (sessionIndex: Int, button: BarPress)? {
        var found: (sessionIndex: Int, button: BarPress)?
        item.onPress = { sessionIndex, button in found = (sessionIndex, button) }
        item.press(button, at: point)
        return found
    }
    let first = card([live])
    let second = card([quiet, quiet, quiet, crash])
    test.check(
        hit(first, at: NSPoint(x: 100, y: 20)).map { $0.sessionIndex == 0 } == true,
        "a press inside the first panel's card resolves that session"
    )
    test.check(
        hit(second, at: NSPoint(x: 100, y: 40)).map { $0.sessionIndex == 3 } == true,
        "a press inside the second panel's card resolves panel slot and session index"
    )
    test.check(
        hit(first, at: NSPoint(x: 300, y: 20)) == nil
            && hit(second, at: NSPoint(x: 180, y: 20)) == nil
            && hit(card([]), at: NSPoint(x: 100, y: 20)) == nil,
        "the gap between cards and empty frames never hit"
    )
    test.check(
        CodingAgentDetection.cardClickAction(
            for: CodingAgentSession(kind: .pi, state: .needsTriage, label: "dotfiles", cwd: "/Users/me/github/dotfiles", pid: 555, source: .triage, host: nil)
        ) == .openWorkdir(cwd: "/Users/me/github/dotfiles"),
        "a left click on a crash card opens its working directory instead of dismissing it"
    )
    test.check(
        CodingAgentDetection.cardClickAction(
            for: CodingAgentSession(kind: .pi, state: .needsTriage, label: "PI.DEV", cwd: nil, pid: 556, source: .triage, host: nil)
        ) == .openWorkdir(cwd: nil),
        "a crash card without a known cwd still opens a window at the default directory"
    )
    test.check(
        CodingAgentDetection.cardClickAction(
            for: CodingAgentSession(kind: .pi, state: .needsInfo, label: "x", cwd: nil, pid: 0, source: .remote, host: "buildbox")
        ) == .launchRemoteShell(host: "buildbox"),
        "remote cards launch an ssh window to their host"
    )
    test.check(
        CodingAgentDetection.cardClickAction(
            for: CodingAgentSession(kind: .pi, state: .needsInfo, label: "x", cwd: nil, pid: 321, source: .report, host: nil)
        ) == .focusLocalWindow(pid: 321),
        "local pi cards focus the kitty window running that pid"
    )
    test.check(
        CodingAgentDetection.cardClickAction(
            for: CodingAgentSession(kind: .codex, state: .idle, label: "x", cwd: nil, pid: 0, source: .codex, host: nil)
        ) == nil,
        "codex cards have no action (no pid mapping exists)"
    )

    test.check(
        CodingAgentDetection.cardDismissAction(
            for: CodingAgentSession(kind: .pi, state: .needsTriage, label: "x", cwd: nil, pid: 555, source: .triage, host: nil)
        ) == .dismissTriage(pid: 555),
        "a right press on a crash card is the one manual dismiss"
    )
    test.check(
        CodingAgentDetection.cardDismissAction(
            for: CodingAgentSession(kind: .pi, state: .needsInfo, label: "x", cwd: nil, pid: 321, source: .report, host: nil)
        ) == nil
            && CodingAgentDetection.cardDismissAction(
                for: CodingAgentSession(kind: .pi, state: .needsInfo, label: "x", cwd: nil, pid: 0, source: .remote, host: "buildbox")
            ) == nil
            && CodingAgentDetection.cardDismissAction(
                for: CodingAgentSession(kind: .codex, state: .idle, label: "x", cwd: nil, pid: 0, source: .codex, host: nil)
            ) == nil,
        "a right press never dismisses local, remote, or codex cards"
    )

    do {
        test.check(
            { guard let pressed = hit(second, .right, at: NSPoint(x: 100, y: 40)) else { return false }
              return second.sessions[pressed.sessionIndex] == crash
                  && CodingAgentDetection.cardDismissAction(for: crash) == .dismissTriage(pid: 555)
            }(),
            "a right press resolving to a crash card's frame yields that card's dismiss"
        )
        test.check(
            { guard let pressed = hit(card([live]), .right, at: NSPoint(x: 100, y: 20)) else { return false }
              return pressed.sessionIndex == 0 && CodingAgentDetection.cardDismissAction(for: live) == nil
            }(),
            "a right press resolving to a live-session card's frame yields no dismiss"
        )
    }

    let lsJson = Data(
        """
        [{"id":1,"is_focused":false,"tabs":[{"windows":[
          {"id":11,"foreground_processes":[{"pid":500}]},
          {"id":12,"foreground_processes":[{"pid":431},{"pid":321}]}
        ]}]},{"id":2,"tabs":[]}]
        """.utf8
    )
    test.check(
        KittyJump.windowId(containingPid: 321, lsOutput: lsJson) == 12,
        "the window whose foreground processes carry the pid resolves by id"
    )
    test.check(
        KittyJump.windowId(containingPid: 999, lsOutput: lsJson) == nil,
        "a pid no window carries resolves to nothing (silent no-op)"
    )
    test.check(
        KittyJump.windowId(containingPid: 321, lsOutput: Data("not json".utf8)) == nil,
        "a failed ls never throws — the jump just no-ops"
    )

    let sock = KittyJump.socket
    test.check(
        KittyJump.workdirPlan(socketAvailable: true, cwd: "/Users/me/github/dotfiles")
            == .remoteControl(["@", "--to", sock, "launch", "--type=window", "--cwd", "/Users/me/github/dotfiles"]),
        "a live socket opens the crash workdir as a remote-control window in the running kitty"
    )
    test.check(
        KittyJump.workdirPlan(socketAvailable: true, cwd: nil)
            == .remoteControl(["@", "--to", sock, "launch", "--type=window"]),
        "an unknown cwd keeps kitty's default directory (no --cwd argument)"
    )
    test.check(
        KittyJump.workdirPlan(socketAvailable: false, cwd: "/Users/me/github/dotfiles")
            == .spawnKitty(arguments: ["--directory", "/Users/me/github/dotfiles"], cwd: "/Users/me/github/dotfiles"),
        "with no socket the same click spawns the kitty binary in the workdir instead of no-oping"
    )
    test.check(
        KittyJump.workdirPlan(socketAvailable: false, cwd: nil)
            == .spawnKitty(arguments: [], cwd: nil),
        "no socket and no cwd spawns a plain kitty"
    )
    test.check(
        KittyJump.remotePlan(socketAvailable: true, host: "buildbox")
            == .remoteControl(["@", "--to", sock, "launch", "--type=window", "ssh", "buildbox"]),
        "a live socket opens the remote card's ssh window through the socket"
    )
    test.check(
        KittyJump.remotePlan(socketAvailable: false, host: "buildbox")
            == .spawnKitty(arguments: ["ssh", "buildbox"], cwd: nil),
        "no socket runs kitty's trailing command form directly (kitty ssh host)"
    )
    test.check(
        KittyJump.focusArguments(windowId: 12)
            == ["@", "--to", sock, "focus-window", "--match", "id:12"],
        "the live-session focus path keeps its unchanged argv — focus-window by window id"
    )
    test.check(
        KittyJump.launchedWindowId(from: Data("12\n".utf8)) == 12,
        "the launched window id parses from @ launch stdout for the follow-up focus"
    )
    test.check(
        KittyJump.launchedWindowId(from: Data("kitty is not running".utf8)) == nil,
        "launch stdout that is not a window id makes the follow-up focus a silent no-op"
    )
}

private func codexIconRule(_ test: inout SelfTest) {
    test.check(
        (AgentAssets.codexIcon?.size.width ?? 0) > 1 && (AgentAssets.codexIcon?.size.height ?? 0) > 1,
        "the codex mark embeds at a real intrinsic size (CoreSVG reads 1em as 1×1 pt)"
    )
}

private func agentMonitorSettingsRules(_ test: inout SelfTest) {
    test.check(
        AgentMonitorSettings(PluginSettings.fixture(
            ["remote-hosts": "[\"buildbox\", \"user@desktop\"]"], plugin: "agent-monitor"
        )).remoteHosts == ["buildbox", "user@desktop"],
        "bar remote-agent-hosts parsed as a string array"
    )
    test.check(
        AgentMonitorSettings(PluginSettings.fixture(["remote-hosts": "[]"], plugin: "agent-monitor")).remoteHosts.isEmpty,
        "empty remote-agent-hosts accepted"
    )
    let unquoted = PluginSettings.fixture(["remote-hosts": "[buildbox]"], plugin: "agent-monitor")
    let unquotedHosts = AgentMonitorSettings(unquoted).remoteHosts
    test.check(!unquoted.report.isEmpty && unquotedHosts.isEmpty, "unquoted host entries rejected")
    let whitespace = PluginSettings.fixture(["remote-hosts": "[\"a b\"]"], plugin: "agent-monitor")
    let whitespaceHosts = AgentMonitorSettings(whitespace).remoteHosts
    test.check(
        whitespaceHosts.isEmpty
            && whitespace.report.map(\.message) == [
                "holds `a b`, which is empty or has whitespace; the key keeps its default"
            ],
        "hosts containing whitespace rejected"
    )
    let bare = PluginSettings.fixture(["remote-hosts": "\"buildbox\""], plugin: "agent-monitor")
    let bareHosts = AgentMonitorSettings(bare).remoteHosts
    test.check(!bare.report.isEmpty && bareHosts.isEmpty, "a bare string is not a host list")
    let unread = PluginSettings.fixture(["remote-poll": "5"], plugin: "agent-monitor")
    _ = AgentMonitorSettings(unread).remoteHosts
    test.check(unread.report.map(\.message) == ["key `remote-poll` was not read"], "unknown bar key rejected")
    test.check(
        AgentMonitorSettings(PluginSettings.fixture(
            ["remote-hosts": "[ \"build,alias\", \"buildbox\" ]"], plugin: "agent-monitor"
        )).remoteHosts == ["build,alias", "buildbox"],
        "a comma inside a JSON-quoted host stays inside that host"
    )
    test.check(
        AgentMonitorSettings(PluginSettings.fixture([:], plugin: "agent-monitor")).remoteHosts.isEmpty,
        "a document without remote-agent-hosts keeps the empty default"
    )
}

private func piTypeBody(_ name: String, in source: String) -> String {
    guard
        let start = source.range(of: "export type \(name) = "),
        let end = source.range(of: ";", range: start.upperBound..<source.endIndex)
    else { return "" }
    return String(source[start.upperBound..<end.lowerBound])
}

private func piQuotedStrings(_ text: String) -> [String] {
    text.split(separator: "\"", omittingEmptySubsequences: false).enumerated().compactMap { index, part in
        index % 2 == 1 ? String(part) : nil
    }
}

private func piConstant(_ name: String, in source: String) -> String {
    guard
        let start = source.range(of: "const \(name) = "),
        let end = source.range(of: ";\n", range: start.upperBound..<source.endIndex)
    else { return "" }
    return String(source[start.upperBound..<end.lowerBound])
}

private func piTemplateStrings(_ text: String) -> [String] {
    text.split(separator: "`", omittingEmptySubsequences: false).enumerated().compactMap { index, part in
        index % 2 == 1 ? String(part) : nil
    }
}

private func piWriteRecordKeys(in source: String) -> [String] {
    guard
        let function = source.range(of: "function writeRecord("),
        let object = source.range(of: "JSON.stringify({", range: function.upperBound..<source.endIndex),
        let end = source.range(of: "})", range: object.upperBound..<source.endIndex)
    else { return [] }
    return source[object.upperBound..<end.lowerBound].split(separator: "\n").compactMap { line in
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasSuffix(",") { text.removeLast() }
        guard !text.isEmpty else { return nil }
        return (text.split(separator: ":").first.map(String.init) ?? text)
            .trimmingCharacters(in: .whitespaces)
    }
}

private func piIntegrationFormatRules(_ test: inout SelfTest) {
    let raw = CommandLine.arguments.first ?? ""
    let executable = raw.hasPrefix("/")
        ? raw
        : FileManager.default.currentDirectoryPath + "/" + raw
    let checkout = FileManager.default.currentDirectoryPath
    let candidates = [
        URL(fileURLWithPath: executable).deletingLastPathComponent()
            .appendingPathComponent("../share/mac-overflow-overview/AgentMonitor/integrations/pi-agent-state.ts")
            .standardizedFileURL.path,
        checkout + "/plugins/AgentMonitor/integrations/pi-agent-state.ts",
        checkout + "/external/AgentMonitor/integrations/pi-agent-state.ts",
    ]
    let found = candidates.first { FileManager.default.fileExists(atPath: $0) }
    test.check(
        found != nil,
        "the pi integration is at one of \(candidates.joined(separator: ", "))"
    )
    let source = found.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ""
    let reported = piQuotedStrings(piTypeBody("ReportedState", in: source))
    let swiftStates = [CodingAgentState.working, .idle, .needsInfo, .readyForHuman].map { state in
        CodingAgentSession(
            kind: .pi,
            state: state,
            label: "",
            cwd: nil,
            pid: 0,
            source: .report,
            host: nil
        ).stateText
    }
    test.check(
        reported.count == swiftStates.count && reported.sorted() == swiftStates.sorted(),
        "the ReportedState literals are the stateText of working, idle, needsInfo and readyForHuman: \(reported)"
    )
    let keys = piWriteRecordKeys(in: source)
    let sample: [String: Any] = [
        "agent": "pi",
        "state": "ready-for-human",
        "cwd": "/Users/me/github/wm",
        "updatedAt": 1788528122266,
    ]
    let parsed = (try? JSONSerialization.data(withJSONObject: sample)).flatMap {
        CodingAgentDetection.parseStatusRecord(pid: 7, json: $0)
    }
    test.check(
        keys.sorted() == ["agent", "cwd", "state", "updatedAt"]
            && parsed == CodingAgentStatusRecord(
                pid: 7,
                kind: .pi,
                state: .readyForHuman,
                cwd: "/Users/me/github/wm",
                updatedAt: 1788528122266
            ),
        "writeRecord writes the keys parseStatusRecord reads: \(keys)"
    )
    let stateDirLiteral = piQuotedStrings(piConstant("STATE_DIR", in: source)).first ?? ""
    let record = piConstant("RECORD", in: source)
    let recorded = (piTemplateStrings(record).first ?? "")
        .replacingOccurrences(of: "${process.pid}", with: "4242")
    test.check(
        record.contains("STATE_DIR")
            && stateDirLiteral == ".local/state/mac-overflow-overview/agents"
            && CodingAgentMonitor.recordsDir().path.hasSuffix("/" + stateDirLiteral)
            && recorded == "4242.json"
            && Int32(URL(fileURLWithPath: recorded).deletingPathExtension().lastPathComponent) == 4242,
        "the integration writes <pid>.json under the records directory the monitor reads: \(stateDirLiteral) \(recorded)"
    )
}

private func agentMonitorFeatureRules(_ test: inout SelfTest) {
    let feature = Feature(context: BarContext(settings: .fixture([:], plugin: "agent-monitor")))
    test.check(
        feature.makeItem(for: .leading) is AgentCardsItem
            && feature.makeItem(for: .heading) == nil
            && feature.makeItem(for: .section) == nil,
        "the agent monitor makes a card item for the leading slot and nothing for the heading and section slots"
    )
}
