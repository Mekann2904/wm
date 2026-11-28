@testable import OverflowKit
import AppKit
import Foundation

extension SelfTest {
    mutating func barDisplayRules() {
        clockFormatting()
        codingAgentRules()
        attentionInboxRules()
        attentionCardActionRules()
        calendarRules()
        geometryMapping()
        notchPlacement()
        calendarPopupRules()
        dnsSwitchRules()
        styleConstantsParity()
        barPanelViewLifetimeRules()
    }

    private mutating func clockFormatting() {
        var components = DateComponents()
        components.year = 2026; components.month = 8; components.day = 27
        components.hour = 13; components.minute = 5
        components.second = 7
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let date = calendar.date(from: components)!
        check(
            BarFormat.clock(date, timeZone: TimeZone(identifier: "Asia/Tokyo")!) == "2026/08/27 13:05:07",
            "clock must render %Y/%m/%d %H:%M:%S with zero padding"
        )
    }

    private mutating func codingAgentRules() {
        let fixture = """
         101 /nix/store/node/bin/node /nix/store/pi-coding-agent/bin/cli.js
         102 /Users/me/.local/bin/pi --model test
         201 /opt/homebrew/bin/codex
         301 /usr/bin/rg codex
         302 /bin/zsh -c echo pi
        """
        let processes = CodingAgentDetection.parse(fixture)
        check(processes.count == 3, "agent detector finds Pi/Codex executables without prompt substring false positives")
        check(CodingAgentDetection.parse("").isEmpty, "unavailable process data safely renders no agent cards")

        let records: [CodingAgentStatusRecord] = [
            CodingAgentStatusRecord(pid: 101, kind: .pi, state: .working, cwd: "/Users/me/github/dotfiles", updatedAt: 1788528122266),
            CodingAgentStatusRecord(pid: 102, kind: .pi, state: .idle, cwd: "/Users/me/github/playground", updatedAt: 1788528122266),
        ]
        let piCards = CodingAgentDetection.piSessions(
            pids: [101, 102],
            records: records,
            fallback: { pid in (cwd: "/Users/me/fallback", working: pid == 101) }
        )
        check(
            piCards == [
                CodingAgentSession(kind: .pi, state: .working, label: "dotfiles", cwd: "/Users/me/github/dotfiles", pid: 101, source: .report, host: nil),
                CodingAgentSession(kind: .pi, state: .idle, label: "playground", cwd: "/Users/me/github/playground", pid: 102, source: .report, host: nil),
            ],
            "each live pi pid renders its own card with its own state and cwd-basename label"
        )
        check(
            CodingAgentDetection.piSessions(
                pids: [101],
                records: [],
                fallback: { _ in (cwd: "/Users/me/github/dotfiles", working: true) }
            ) == [CodingAgentSession(kind: .pi, state: .working, label: "dotfiles", cwd: "/Users/me/github/dotfiles", pid: 101, source: .fallback, host: nil)],
            "record-less pids fall back to the cwd-attributed session tail"
        )
        check(
            CodingAgentDetection.piSessions(
                pids: [101],
                records: [],
                fallback: { _ in (cwd: nil, working: nil) }
            ) == [CodingAgentSession(kind: .pi, state: .idle, label: "PI.DEV", cwd: nil, pid: 101, source: .fallback, host: nil)],
            "unknown cwd renders the kind fallback label and idle"
        )
        check(
            CodingAgentDetection.sessionLabel(cwd: "/", fallback: "PI.DEV") == "PI.DEV"
                && CodingAgentDetection.sessionLabel(cwd: nil, fallback: "CODEX") == "CODEX"
                && CodingAgentDetection.sessionLabel(cwd: "/Users/me/x", fallback: "F") == "x",
            "labels derive from the cwd basename with fallbacks for root/nil"
        )

        check(
            CodingAgentDetection.codexSessions(processAlive: false, rollouts: [(true, "dotfiles")]).isEmpty,
            "codex cards require a live codex process"
        )
        check(
            CodingAgentDetection.codexSessions(processAlive: true, rollouts: [])
                == [CodingAgentSession(kind: .codex, state: .idle, label: "CODEX", cwd: nil, pid: 0, source: .codex, host: nil)],
            "a live codex without rollouts yet renders one idle card"
        )
        check(
            CodingAgentDetection.codexSessions(processAlive: true, rollouts: [(true, "dotfiles"), (false, "")])
                == [
                    CodingAgentSession(kind: .codex, state: .working, label: "dotfiles", cwd: nil, pid: 0, source: .codex, host: nil),
                    CodingAgentSession(kind: .codex, state: .idle, label: "CODEX", cwd: nil, pid: 0, source: .codex, host: nil),
                ],
            "each fresh rollout renders its own card; label-less rollouts use the fallback"
        )

        check(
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

        check(
            CodingAgentDetection.remoteFrames(from: "a\n---\n").frames == [["a"]]
                && CodingAgentDetection.remoteFrames(from: "a\n---\n").remainder == "",
            "a complete frame extracts with no remainder"
        )
        check(
            CodingAgentDetection.remoteFrames(from: "\n---\n").frames == [[""]],
            "an empty snapshot (all sessions gone) is a complete frame, not a wait"
        )
        check(
            CodingAgentDetection.remoteFrames(from: "x\n---\ny\nz\n").frames == [["x"]]
                && CodingAgentDetection.remoteFrames(from: "x\n---\ny\nz\n").remainder == "y\nz\n",
            "lines after the last marker stay buffered for the next frame"
        )
        check(
            CodingAgentDetection.remoteFrames(from: "partial-without-newline").frames.isEmpty
                && CodingAgentDetection.remoteFrames(from: "partial-without-newline").remainder == "partial-without-newline",
            "a partial line never yields a frame"
        )
        check(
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
        check(
            remoteCards(frameAt: frameTime, connectionEndedAt: nil, now: frameTime.addingTimeInterval(30)) == [remoteCard],
            "a fresh frame on a live connection renders the remote card"
        )
        check(
            remoteCards(frameAt: frameTime, connectionEndedAt: nil, now: frameTime.addingTimeInterval(600)) == [remoteCard],
            "a remote session that waits for you keeps its card however long its connection stays live"
        )
        check(
            remoteCards(
                frameAt: frameTime,
                connectionEndedAt: frameTime.addingTimeInterval(480),
                now: frameTime.addingTimeInterval(600)
            ).isEmpty,
            "a card disappears once its connection has been down longer than the grace window"
        )
        check(
            remoteCards(
                frameAt: frameTime,
                connectionEndedAt: frameTime.addingTimeInterval(25),
                now: frameTime.addingTimeInterval(30)
            ) == [remoteCard],
            "a connection that just dropped keeps the card for the grace window"
        )
        check(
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
        check(
            PiSessionTail.isWorking(lines: [piHeader, piLine("user")]),
            "a submitted user message means the model call is in flight (thinking phase writes nothing)"
        )
        check(
            PiSessionTail.isWorking(lines: [piLine("assistant", stopReason: "toolUse")]),
            "an assistant message that stopped on a tool call means tools are running"
        )
        check(
            PiSessionTail.isWorking(lines: [piLine("toolResult")]),
            "a tool result means the next model call is pending"
        )
        check(
            !PiSessionTail.isWorking(lines: [piLine("assistant", stopReason: "stop"), "{\"type\":\"model_change\"}"]),
            "post-turn settings entries are skipped so the settled turn decides"
        )
        for settled in ["stop", "length", "error", "aborted"] {
            check(
                !PiSessionTail.isWorking(lines: [piLine("user"), piLine("assistant", stopReason: settled)]),
                "pi tail ending on assistant stopReason=\(settled) is idle"
            )
        }
        check(
            !PiSessionTail.isWorking(lines: [piLine("assistant", stopReason: "stop"), "{\"type\":\"message\",\"message\":{\"role\":\"custom\",\"customType\":\"voice-notify\"}}"]),
            "extension custom messages written after a turn do not resurrect working"
        )
        check(
            !PiSessionTail.isWorking(lines: [piLine("bashExecution")]),
            "a user `!` shell execution does not run the agent loop"
        )
        check(
            PiSessionTail.isWorking(lines: [piLine("compactionSummary")]),
            "auto-compaction retries continue the run"
        )
        check(
            !PiSessionTail.isWorking(lines: [piHeader]),
            "a session with no messages yet is idle"
        )

        func codexLine(_ payloadType: String) -> String {
            let entry: [String: Any] = ["type": "event_msg", "payload": ["type": payloadType]]
            let data = try! JSONSerialization.data(withJSONObject: entry)
            return String(decoding: data, as: UTF8.self)
        }
        check(
            CodexSessionTail.isWorking(lines: [codexLine("task_started")]),
            "task_started opens a codex turn"
        )
        check(
            CodexSessionTail.isWorking(lines: [codexLine("task_started"), codexLine("token_count")]),
            "mid-turn token_count keeps the turn marked working"
        )
        check(
            CodexSessionTail.isWorking(lines: ["{\"type\":\"turn_context\"}"]),
            "a persisted turn_context row means a turn began"
        )
        for settled in ["task_complete", "turn_aborted"] {
            check(
                !CodexSessionTail.isWorking(lines: [codexLine("task_started"), codexLine(settled)]),
                "codex tail ending on \(settled) is idle"
            )
        }
        check(
            !CodexSessionTail.isWorking(lines: [codexLine("thread_settings_applied")]),
            "a freshly booted codex waiting at the prompt is idle"
        )
        check(
            !CodexSessionTail.isWorking(lines: ["{\"type\":\"session_meta\"}"]),
            "session metadata alone is idle"
        )

        check(
            CodingAgentMonitor.completeLines(in: "{\"cut\":1", startsMidLine: true) == []
                && CodingAgentMonitor.completeLines(in: "", startsMidLine: false) == [],
            "a chunk with no line boundary yields no complete lines"
        )
        check(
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
            check(
                rotation.cancel == ["/a"] && rotation.add == ["/c"],
                "session rotation cancels retired files and arms new ones only"
            )
            let dup = CodingAgentMonitor.watchPlan(
                current: ["/a", "/a"],
                new: ["/a"]
            )
            check(
                dup.cancel.isEmpty && dup.add.isEmpty,
                "duplicate paths collapse instead of double-arming watchers"
            )
            let drained = CodingAgentMonitor.watchPlan(
                current: ["/a", "/b"],
                new: []
            )
            check(
                drained.cancel.sorted() == ["/a", "/b"] && drained.add.isEmpty,
                "a refresh that reads nothing cancels every file watcher"
            )
        }
        check(
            CodingAgentDetection.isWorking(kind: .pi, lines: [], giantLastLine: true),
            "a last line too large for the read window (pasted-image message) reads as working"
        )

        func recordData(_ agent: String, _ state: String, cwd: String? = nil) -> Data {
            var object: [String: Any] = ["agent": agent, "state": state, "updatedAt": 1788528122266]
            if let cwd { object["cwd"] = cwd }
            return try! JSONSerialization.data(withJSONObject: object)
        }
        check(
            CodingAgentDetection.parseStatusRecord(pid: 42, json: recordData("pi", "working", cwd: "/Users/me/github/dotfiles"))
                == CodingAgentStatusRecord(pid: 42, kind: .pi, state: .working, cwd: "/Users/me/github/dotfiles", updatedAt: 1788528122266),
            "the pi integration's record parses with its cwd"
        )
        check(
            CodingAgentDetection.parseStatusRecord(pid: 42, json: recordData("pi", "idle"))
                == CodingAgentStatusRecord(pid: 42, kind: .pi, state: .idle, cwd: nil, updatedAt: 1788528122266),
            "an idle report without cwd parses"
        )
        check(
            CodingAgentDetection.parseStatusRecord(pid: 42, json: Data("not json".utf8)) == nil
                && CodingAgentDetection.parseStatusRecord(pid: 42, json: recordData("claude", "working")) == nil
                && CodingAgentDetection.parseStatusRecord(pid: 42, json: Data("{\"agent\":\"pi\"}".utf8)) == nil,
            "unparseable, unknown-agent, and stateless records are ignored"
        )
    }

    private mutating func attentionInboxRules() {
        func recordData(_ agent: String, _ state: String, cwd: String? = nil) -> Data {
            var object: [String: Any] = ["agent": agent, "state": state, "updatedAt": 1788528122266]
            if let cwd { object["cwd"] = cwd }
            return try! JSONSerialization.data(withJSONObject: object)
        }

        check(
            CodingAgentDetection.parseStatusRecord(pid: 42, json: recordData("pi", "needs-info", cwd: "/a/b"))?.state == .needsInfo
                && CodingAgentDetection.parseStatusRecord(pid: 42, json: recordData("pi", "ready-for-human"))?.state == .readyForHuman,
            "attention vocabulary parses into needsInfo and readyForHuman"
        )
        check(
            CodingAgentDetection.parseStatusRecord(pid: 42, json: recordData("pi", "some-future-state"))?.state == .idle,
            "unknown state strings still parse as idle (old records and remote hosts)"
        )
        check(
            CodingAgentDetection.parseStatusRecord(pid: 42, json: recordData("pi", "needs-info"))?.updatedAt == 1788528122266,
            "updatedAt (epoch ms) parses for the crash-freshness decision"
        )
        check(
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
        check(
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
        check(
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
        check(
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
        check(
            CodingAgentDetection.triagePlan(
                records: ["/r/900.json": triageRecord(900, ageSeconds: 60)],
                files: ["/r/900.json"],
                processes: [CodingAgentProcess(pid: 900, kind: .pi)],
                now: now
            ) == ([], [] as [String]),
            "a record whose pid is still live is neither a card nor swept"
        )
        check(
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
            check(
                capped.sessions.map(\.pid) == [6, 5, 4, 3]
                    && capped.sessions.allSatisfy { $0.state == .needsTriage && $0.source == .triage }
                    && capped.filesToDelete.isEmpty,
                "triage cards cap at the newest 4; beyond-cap files linger for dismissal rotation"
            )
        }

        func session(_ state: CodingAgentState, _ source: CodingAgentSource, kind: CodingAgentKind = .pi) -> CodingAgentSession {
            CodingAgentSession(kind: kind, state: state, label: "x", cwd: nil, pid: 1, source: source, host: source == .remote ? "h" : nil)
        }
        check(
            CodingAgentDetection.isCardVisible(session(.needsInfo, .report))
                && CodingAgentDetection.isCardVisible(session(.readyForHuman, .report))
                && CodingAgentDetection.isCardVisible(session(.needsInfo, .remote))
                && CodingAgentDetection.isCardVisible(session(.readyForHuman, .remote))
                && CodingAgentDetection.isCardVisible(session(.needsTriage, .triage)),
            "attention states draw cards from report, remote, and triage sources"
        )
        check(
            !CodingAgentDetection.isCardVisible(session(.working, .report))
                && !CodingAgentDetection.isCardVisible(session(.idle, .report))
                && !CodingAgentDetection.isCardVisible(session(.working, .remote))
                && !CodingAgentDetection.isCardVisible(session(.idle, .remote)),
            "healthy working and idle sessions never draw"
        )
        check(
            !CodingAgentDetection.isCardVisible(session(.idle, .fallback))
                && !CodingAgentDetection.isCardVisible(session(.working, .fallback)),
            "fallback-detected sessions make no claim on the human's attention"
        )
        check(
            CodingAgentDetection.isCardVisible(session(.idle, .codex, kind: .codex))
                && !CodingAgentDetection.isCardVisible(session(.working, .codex, kind: .codex)),
            "codex keeps a card only while idle — idle means waiting for you"
        )
        check(
            CodingAgentDetection.statusPillText(for: .needsInfo) == "NEEDS INFO"
                && CodingAgentDetection.statusPillText(for: .readyForHuman) == "READY"
                && CodingAgentDetection.statusPillText(for: .needsTriage) == "CRASHED"
                && CodingAgentDetection.statusPillText(for: .idle) == "IDLE",
            "pill labels stay short enough for the 178pt card"
        )
    }

    private mutating func attentionCardActionRules() {
        let live = CodingAgentSession(kind: .pi, state: .needsInfo, label: "x", cwd: nil, pid: 321, source: .report, host: nil)
        let crash = CodingAgentSession(kind: .pi, state: .needsTriage, label: "dotfiles", cwd: "/Users/me/github/dotfiles", pid: 555, source: .triage, host: nil)
        let quiet = CodingAgentSession(kind: .pi, state: .working, label: "x", cwd: nil, pid: 1, source: .report, host: nil)
        func row(_ x: CGFloat, _ sessions: [CodingAgentSession]) -> BarItemPlacement {
            let item = AgentCardsItem()
            item.sessions = sessions
            let frame = NSRect(x: x, y: 0, width: item.extent, height: 57)
            item.frame = frame
            return BarItemPlacement(item: item, frame: frame)
        }
        let panels = [
            [row(0, [live])],
            [row(400, [quiet, quiet, quiet, crash])],
            [row(600, [live, crash])],
        ]
        func press(_ button: BarPress, at point: NSPoint, panels: [[BarItemPlacement]] = panels) -> (panel: Int, sessionIndex: Int)? {
            var hit: (panel: Int, sessionIndex: Int)?
            for (panel, placements) in panels.enumerated() {
                for placement in placements {
                    (placement.item as? AgentCardsItem)?.onPress = { sessionIndex, _ in hit = (panel, sessionIndex) }
                }
            }
            BarController.forwardPresses(
                leftEdge: button == .left,
                rightEdge: button == .right,
                at: point,
                panels: panels,
                popupFrame: nil
            )
            return hit
        }
        check(
            press(.left, at: NSPoint(x: 100, y: 20)).map { $0.panel == 0 && $0.sessionIndex == 0 } == true,
            "a press inside the first panel's card resolves that session"
        )
        check(
            press(.left, at: NSPoint(x: 500, y: 40)).map { $0.panel == 1 && $0.sessionIndex == 3 } == true,
            "a press inside the second panel's card resolves panel slot and session index"
        )
        check(
            press(.left, at: NSPoint(x: 300, y: 20)) == nil
                && press(.left, at: NSPoint(x: 780, y: 20)) == nil
                && press(.left, at: NSPoint(x: 100, y: 20), panels: []) == nil,
            "the gap between cards and empty frames never hit"
        )

        check(
            CodingAgentDetection.cardClickAction(
                for: CodingAgentSession(kind: .pi, state: .needsTriage, label: "dotfiles", cwd: "/Users/me/github/dotfiles", pid: 555, source: .triage, host: nil)
            ) == .openWorkdir(cwd: "/Users/me/github/dotfiles"),
            "a left click on a crash card opens its working directory instead of dismissing it"
        )
        check(
            CodingAgentDetection.cardClickAction(
                for: CodingAgentSession(kind: .pi, state: .needsTriage, label: "PI.DEV", cwd: nil, pid: 556, source: .triage, host: nil)
            ) == .openWorkdir(cwd: nil),
            "a crash card without a known cwd still opens a window at the default directory"
        )
        check(
            CodingAgentDetection.cardClickAction(
                for: CodingAgentSession(kind: .pi, state: .needsInfo, label: "x", cwd: nil, pid: 0, source: .remote, host: "buildbox")
            ) == .launchRemoteShell(host: "buildbox"),
            "remote cards launch an ssh window to their host"
        )
        check(
            CodingAgentDetection.cardClickAction(
                for: CodingAgentSession(kind: .pi, state: .needsInfo, label: "x", cwd: nil, pid: 321, source: .report, host: nil)
            ) == .focusLocalWindow(pid: 321),
            "local pi cards focus the kitty window running that pid"
        )
        check(
            CodingAgentDetection.cardClickAction(
                for: CodingAgentSession(kind: .codex, state: .idle, label: "x", cwd: nil, pid: 0, source: .codex, host: nil)
            ) == nil,
            "codex cards have no action (no pid mapping exists)"
        )

        check(
            CodingAgentDetection.cardDismissAction(
                for: CodingAgentSession(kind: .pi, state: .needsTriage, label: "x", cwd: nil, pid: 555, source: .triage, host: nil)
            ) == .dismissTriage(pid: 555),
            "a right press on a crash card is the one manual dismiss"
        )
        check(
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
            let sessions = [live, crash]
            check(
                { guard let hit = press(.right, at: NSPoint(x: 850, y: 20)), sessions.indices.contains(hit.sessionIndex)
                  else { return false }
                  return hit.panel == 2
                      && CodingAgentDetection.cardDismissAction(for: sessions[hit.sessionIndex]) == .dismissTriage(pid: 555)
                }(),
                "a right press resolving to a crash card's frame yields that card's dismiss"
            )
            check(
                { guard let hit = press(.right, at: NSPoint(x: 650, y: 20)), sessions.indices.contains(hit.sessionIndex)
                  else { return false }
                  return hit.panel == 2
                      && CodingAgentDetection.cardDismissAction(for: sessions[hit.sessionIndex]) == nil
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
        check(
            KittyJump.windowId(containingPid: 321, lsOutput: lsJson) == 12,
            "the window whose foreground processes carry the pid resolves by id"
        )
        check(
            KittyJump.windowId(containingPid: 999, lsOutput: lsJson) == nil,
            "a pid no window carries resolves to nothing (silent no-op)"
        )
        check(
            KittyJump.windowId(containingPid: 321, lsOutput: Data("not json".utf8)) == nil,
            "a failed ls never throws — the jump just no-ops"
        )

        let sock = KittyJump.socket
        check(
            KittyJump.workdirPlan(socketAvailable: true, cwd: "/Users/me/github/dotfiles")
                == .remoteControl(["@", "--to", sock, "launch", "--type=window", "--cwd", "/Users/me/github/dotfiles"]),
            "a live socket opens the crash workdir as a remote-control window in the running kitty"
        )
        check(
            KittyJump.workdirPlan(socketAvailable: true, cwd: nil)
                == .remoteControl(["@", "--to", sock, "launch", "--type=window"]),
            "an unknown cwd keeps kitty's default directory (no --cwd argument)"
        )
        check(
            KittyJump.workdirPlan(socketAvailable: false, cwd: "/Users/me/github/dotfiles")
                == .spawnKitty(arguments: ["--directory", "/Users/me/github/dotfiles"], cwd: "/Users/me/github/dotfiles"),
            "with no socket the same click spawns the kitty binary in the workdir instead of no-oping"
        )
        check(
            KittyJump.workdirPlan(socketAvailable: false, cwd: nil)
                == .spawnKitty(arguments: [], cwd: nil),
            "no socket and no cwd spawns a plain kitty"
        )
        check(
            KittyJump.remotePlan(socketAvailable: true, host: "buildbox")
                == .remoteControl(["@", "--to", sock, "launch", "--type=window", "ssh", "buildbox"]),
            "a live socket opens the remote card's ssh window through the socket"
        )
        check(
            KittyJump.remotePlan(socketAvailable: false, host: "buildbox")
                == .spawnKitty(arguments: ["ssh", "buildbox"], cwd: nil),
            "no socket runs kitty's trailing command form directly (kitty ssh host)"
        )
        check(
            KittyJump.focusArguments(windowId: 12)
                == ["@", "--to", sock, "focus-window", "--match", "id:12"],
            "the live-session focus path keeps its unchanged argv — focus-window by window id"
        )
        check(
            KittyJump.launchedWindowId(from: Data("12\n".utf8)) == 12,
            "the launched window id parses from @ launch stdout for the follow-up focus"
        )
        check(
            KittyJump.launchedWindowId(from: Data("kitty is not running".utf8)) == nil,
            "launch stdout that is not a window id makes the follow-up focus a silent no-op"
        )
    }

    private mutating func calendarRules() {
        let utc = TimeZone(identifier: "UTC")!

        let august = BarCalendarSpec(year: 2026, month: 8)
        let grid = BarCalendar.monthGrid(august, timeZone: utc)
        check(grid.first?.prefix(6).allSatisfy { $0 == nil } == true, "2026-08 pads 6 leading cells before the Saturday first day")
        check(grid.first?[6] == 1, "2026-08 first day lands on the Sunday-start grid column 6")
        check(grid.flatMap { $0 }.compactMap { $0 } == Array(1...31), "grid carries every day of the month exactly once, in order")
        check(grid.allSatisfy { $0.count == 7 }, "every week row has exactly 7 cells")
        check(grid.count == 5 || grid.count == 6, "month grids span 5 or 6 weeks")

        check(BarCalendar.monthGrid(BarCalendarSpec(year: 2024, month: 3), timeZone: utc).flatMap { $0 }.count % 7 == 0, "all rows are uniform length regardless of trailing padding")
        check(BarCalendar.monthGrid(BarCalendarSpec(year: 2026, month: 13), timeZone: utc) == [], "invalid months render no grid")

        check(BarCalendar.monthTitle(august) == "2026年8月", "month title is yyyy年M月 without zero padding")

        check(BarCalendar.offset(august, byMonths: 1, timeZone: utc) == BarCalendarSpec(year: 2026, month: 9), "next month advances")
        check(BarCalendar.offset(BarCalendarSpec(year: 2016, month: 12), byMonths: 1, timeZone: utc) == BarCalendarSpec(year: 2017, month: 1), "december wraps into january of next year")
        check(BarCalendar.offset(BarCalendarSpec(year: 2025, month: 1), byMonths: -1, timeZone: utc) == BarCalendarSpec(year: 2024, month: 12), "january wraps back into december of previous year")
        check(
            BarCalendar.offset(BarCalendar.offset(august, byMonths: -17, timeZone: utc), byMonths: 17, timeZone: utc) == august,
            "round-trip month offsets restore the original month"
        )
    }

    private mutating func geometryMapping() {
        let primary = CGRect(x: 0, y: 0, width: 3840, height: 2160)
        let barFrame = BarGeometry.barFrame(screenFrame: primary)
        check(near(barFrame.maxY, primary.maxY), "bar pins to the top edge of its screen (position fixed; z-order handles the native bar)")
        check(near(barFrame.height, BarStyle.barHeight), "bar height matches the configured bar height")
        check(near(barFrame.width, primary.width), "bar spans the full display width")

        let offsetScreen = CGRect(x: -1920, y: -240, width: 1920, height: 1080)
        let offsetFrame = BarGeometry.barFrame(screenFrame: offsetScreen)
        check(
            offsetFrame.minX == offsetScreen.minX && near(offsetFrame.maxY, offsetScreen.maxY),
            "each display gets its own bar pinned to ITS top edge"
        )
    }

    private mutating func notchPlacement() {
        check(BarGeometry.isNotchedScreen(topInset: 56, deepestScreenTopInset: 56), "deepest inset screen is the built-in one")
        check(!BarGeometry.isNotchedScreen(topInset: 0, deepestScreenTopInset: 56), "external displays are never notch candidates")
        check(BarGeometry.isNotchedScreen(topInset: 0, deepestScreenTopInset: 0) == false, "single external-only setup has no notch drop")

        let legacy = CGFloat(120) + BarStyle.labelGap * 2
        check(
            BarGeometry.clockSlotWidth(textWidth: 120) == legacy * 2,
            "clock slot doubles the legacy hit width"
        )

        check(BarGeometry.clockTextTopInset(barHeight: BarStyle.barHeight, textHeight: 12, notchDepth: 0) == 0, "no notch keeps centered clock")
        check(BarGeometry.clockTextTopInset(barHeight: BarStyle.barHeight, textHeight: 12, notchDepth: 16) == 8, "shallow notch drops by depth minus safety gap")
        check(BarGeometry.clockTextTopInset(barHeight: BarStyle.barHeight, textHeight: 12, notchDepth: 24) == 16, "medium notch still respects the gap formula")
        check(BarGeometry.clockTextTopInset(barHeight: BarStyle.barHeight, textHeight: 12, notchDepth: 56) == 42, "live machine notch depth drops the clock but caps before the bottom margin (57-12-3)")
        check(BarGeometry.clockTextTopInset(barHeight: 40, textHeight: 12, notchDepth: 56) == 25, "deep notch caps before eating the bottom margin")
        check(BarGeometry.clockTextTopInset(barHeight: 10, textHeight: 12, notchDepth: 30) == 0, "degenerate band keeps centering instead of clipping")

        do {
            let steady = NSRect(x: 100, y: 0, width: 220, height: 57)
            let shifted = NSRect(x: 100, y: 0, width: 230, height: 57)
            let full = NSRect(x: 0, y: 0, width: 3000, height: 57)
            check(
                BarGeometry.clockDirtyRect(previous: steady, current: steady, bounds: full) == steady,
                "a steady tick repaints only the clock slot"
            )
            check(
                BarGeometry.clockDirtyRect(previous: steady, current: shifted, bounds: full) == steady.union(shifted),
                "a width change repaints both the old and new slot pixels"
            )
            check(
                BarGeometry.clockDirtyRect(previous: nil, current: steady, bounds: full) == steady,
                "the first label after layout repaints the slot only"
            )
            check(
                BarGeometry.clockDirtyRect(previous: nil, current: nil, bounds: full) == full,
                "before the first layout the whole strip is the region"
            )
        }
    }

    private mutating func calendarPopupRules() {
        check(BarController.clockWatchInterval <= 0.1, "clock click watch polls fast enough to catch short presses")
        let slots = [
            NSRect(x: 0, y: 0, width: 200, height: 57),
            NSRect(x: 300, y: 0, width: 200, height: 57),
        ]
        check(BarController.clockSlotIndex(containing: NSPoint(x: 100, y: 28), frames: slots) == 0, "clock slot hit-test resolves the first screen")
        check(BarController.clockSlotIndex(containing: NSPoint(x: 400, y: 28), frames: slots) == 1, "clock slot hit-test resolves the second screen")
        check(BarController.clockSlotIndex(containing: NSPoint(x: 250, y: 28), frames: slots) == nil, "the gap between slots is not a click target")
        check(BarController.clockSlotIndex(containing: NSPoint(x: 0, y: 0), frames: [.zero]) == nil, "zero-frame placeholder screens never match")

        let rect = NSRect(x: 10, y: 20, width: 288, height: 238)
        let path = BarGeometry.islandBadgePath(in: rect)
        let box = path.boundingBoxOfPath
        check(abs(box.minX - rect.minX) < 0.5 && abs(box.maxX - rect.maxX) < 0.5, "badge spans the full width of its frame")
        check(abs(box.minY - rect.minY) < 0.5 && abs(box.maxY - rect.maxY) < 0.5, "badge height matches its frame")
        check(CalendarPopupBadgeShape.bottomRadius == 22, "bottom-only rounding radius stays put")

        check(
            BarGeometry.calendarBadgeWidth(screenWidth: 2560, notchWidth: 347, columns: 2) == 1041,
            "badge width = two columns of notch * 1.5"
        )
        check(
            BarGeometry.calendarBadgeWidth(screenWidth: 1000, notchWidth: 900, columns: 2) == 1000,
            "an absurd notch estimate is capped by the screen width"
        )
        for (screenWidth, notchWidth) in [(1512.0, 520.0), (1024.0, 520.0), (1024.0, 150.0), (2560.0, 520.0)] {
            let screen = NSRect(x: 0, y: 0, width: screenWidth, height: 1000)
            let width = CalendarPopupPanel.size(
                forScreenWidth: screen.width,
                notchWidth: CGFloat(notchWidth),
                columns: 2
            ).width
            let left = BarGeometry.barFrame(screenFrame: screen).midX - width / 2
            check(
                width <= screenWidth,
                "the two-column calendar badge is no wider than a \(Int(screenWidth))pt screen at a \(Int(notchWidth))pt notch"
            )
            check(
                left >= 0 && left + width <= screenWidth,
                "the calendar badge hangs inside a \(Int(screenWidth))pt screen at a \(Int(notchWidth))pt notch"
            )
        }
        let estimated = BarGeometry.estimateNotchWidth(
            screenWidth: 1512,
            menuBarBandWindows: [
                (x: 560, width: 150), (x: 892, width: 150),
            ]
        )
        check(near(estimated, 182), "the notch is the empty run between the flanking band clusters")
        check(
            near(CalendarPopupPanel.size(forScreenWidth: 1512, notchWidth: CGFloat(estimated), columns: 2).width, 546),
            "the calendar popup is sized from the measured notch"
        )
        check(
            near(
                BarGeometry.estimateNotchWidth(
                    screenWidth: 1512,
                    menuBarBandWindows: [(x: 850, width: 150)]
                ),
                205.0
            ),
            "a lone band cluster's outer margin is not a notch; it falls back to the physical ratio"
        )
        check(
            near(
                BarGeometry.estimateNotchWidth(
                    screenWidth: 1512,
                    menuBarBandWindows: [(x: 130, width: 520), (x: 1250, width: 30), (x: 1330, width: 132)]
                ),
                205.0
            ),
            "band windows that all fail the centered filter fall back to the physical ratio"
        )
        check(
            near(BarGeometry.estimateNotchWidth(screenWidth: 1512, menuBarBandWindows: []), 205.0),
            "no band windows falls back to the 14\"/16\" physical ratio"
        )

        check(path.contains(CGPoint(x: rect.midX, y: rect.maxY - 1)), "top edge is solid — the badge hangs from the bar")
        check(
            !path.contains(CGPoint(x: rect.minX + 1, y: rect.minY + 1)),
            "bottom corners are rounded away like the Dynamic Island"
        )
    }

    private mutating func dnsSwitchRules() {
        check(
            DnsControl.classify(getDnsServersOutput: "There aren't any DNS Servers set on Wi-Fi.\n") == .provider(.dhcp),
            "unset manual servers classify as DHCP (manual解除状態)"
        )
        check(
            DnsControl.classify(getDnsServersOutput: DnsProvider.cloudflare.servers.joined(separator: "\n")) == .provider(.cloudflare),
            "the exact Cloudflare set classifies as Cloudflare"
        )
        check(
            DnsControl.classify(getDnsServersOutput: DnsProvider.google.servers.reversed().joined(separator: "\n")) == .provider(.google),
            "classification is order-insensitive"
        )
        check(
            DnsControl.classify(getDnsServersOutput: "1.1.1.1\n9.9.9.9") == .custom,
            "unknown server sets classify as custom instead of guessing"
        )
        check(
            DnsControl.classify(getDnsServersOutput: "") == .custom,
            "failed/empty reads classify as custom rather than DHCP"
        )
        check(
            DnsControl.setDnsServersArguments(provider: .dhcp) == ["-setdnsservers", "Wi-Fi", "empty"],
            "DHCP clears manual servers via empty"
        )
        check(
            Array(DnsControl.setDnsServersArguments(provider: .cloudflare).dropFirst(2)) == DnsProvider.cloudflare.servers,
            "providers pass their full v4+v6 server list to networksetup"
        )
        check(
            DnsProvider.dhcp.servers.isEmpty && !DnsProvider.cloudflare.servers.isEmpty,
            "DHCP carries no manual servers while providers do"
        )
        check(
            DnsLatency.parseDigQueryTime(";; Query time: 26 msec\n;; SERVER: 1.1.1.1#53(1.1.1.1)") == 26,
            "dig +stats query time parsing takes the first msec value"
        )
        check(
            DnsLatency.parseDigQueryTime(";; communications error to 1.2.3.4#53: connection refused") == nil,
            "dig failures yield no sample instead of a bogus zero"
        )
        let scutilFixture = """
        DNS configuration

        resolver #1
          search domain[0] : tail123456.ts.net
          nameserver[0] : 100.100.100.100
          nameserver[1] : fd7a:115c:a1e0::53
          if_index : 19 (utun4)

        resolver #2
          nameserver[0] : 2001:db8:50c4:7500:3ae0:8eff:fe5b:c7e
          nameserver[1] : 192.168.1.1
          if_index : 11 (en0)
        """
        check(
            DnsLatency.systemResolverServers(scutilDnsOutput: scutilFixture)
                == ["2001:db8:50c4:7500:3ae0:8eff:fe5b:c7e", "192.168.1.1"],
            "system resolvers exclude Tailscale MagicDNS and keep scutil order"
        )
        check(
            DnsLatency.measurementTarget(provider: .dhcp, systemResolvers: ["192.168.1.1"]) == "192.168.1.1"
                && DnsLatency.measurementTarget(provider: .cloudflare, systemResolvers: ["192.168.1.1"]) == "1.1.1.1"
                && DnsLatency.measurementTarget(provider: .dhcp, systemResolvers: []) == nil,
            "latency targets: providers hit their primary server, DHCP hits the live system resolver"
        )
        check(
            near(CalendarPopupPanel.defaultHeight, 500),
            "the two-column popup keeps the historical 500pt height — DNS is added beside, not below"
        )
        check(
            near(CalendarPopupPanel.size(forScreenWidth: 1512, notchWidth: 347, columns: 2).width, 1041),
            "popup width holds the calendar + DNS columns at notch * 1.5 each"
        )
        check(
            near(BarGeometry.calendarColumnWidth(totalWidth: 614, columns: 2), 307),
            "the calendar column keeps its single-column width inside the doubled popup"
        )
        check(
            ControllerModeViewState.from(modeName: "desktop") == .cursor
                && ControllerModeViewState.from(modeName: "game") == .steam
                && ControllerModeViewState.from(modeName: nil) == .unavailable,
            "controller popup reflects desktop/game companion modes and unavailable state"
        )
        let sectionFrames = BarGeometry.sectionFrames(
            extents: [DnsSectionItem().extent, ControllerCardItem().extent],
            leftColumnWidth: 307,
            titleBottom: CalendarPopupPanel.titleBottom
        )
        check(
            { guard let dnsCards = sectionFrames[0], let controller = sectionFrames[1] else { return false }
              return controller.minY >= 16 && controller.maxY < dnsCards.minY
            }(),
            "controller mode switch fits below DNS cards without overlapping the popup edge"
        )
        check(
            BarAssets.cloudflareIcon != nil && BarAssets.googleIcon != nil,
            "the DNS provider SVGs decode from the Nix-generated asset table"
        )
        check(
            (BarAssets.codexIcon?.size.width ?? 0) > 1 && (BarAssets.codexIcon?.size.height ?? 0) > 1,
            "the codex mark embeds at a real intrinsic size (CoreSVG reads 1em as 1×1 pt)"
        )
        check(
            (BarAssets.cloudflareIcon?.size.width ?? 0) > 1 && (BarAssets.googleIcon?.size.width ?? 0) > 1,
            "DNS provider marks embed at real intrinsic sizes too"
        )
    }

    private mutating func styleConstantsParity() {
        check(near(BarStyle.barHeight, 57), "--bar height matches the measured native menu bar (57pt)")
        check(near(BarStyle.backgroundAlpha, 0.0), "background fill is fully transparent (tint removed)")
        check(BarStyle.fontFamily == "Hack Nerd Font", "fonts use the bar style font family")
        check(near(Double(BarStyle.statusFontSize), 10), "right cluster font size 10 (--default)")
        check(
            NSWindow.Level.statusBar.rawValue == 25,
            "statusBar level stays 25 across SDKs"
        )
        let barLevel = NSWindow.Level.statusBar.rawValue + 1
        let popupLevel = barLevel + 1
        check(
            barLevel > CGWindowLevelForKey(.mainMenuWindow) && barLevel > NSWindow.Level.statusBar.rawValue,
            "bar sits ABOVE the always-visible macOS 26 native menu bar"
        )
        check(
            CGWindowLevelForKey(.popUpMenuWindow) > popupLevel,
            "popup menus still render above the bar stack"
        )
        check(
            CGWindowLevelForKey(.normalWindow) < barLevel,
            "bar covers normal app windows"
        )
    }

    private mutating func barPanelViewLifetimeRules() {
        let controller = BarController(config: Config())
        weak var wired: BarPanelView?
        autoreleasepool {
            let view = BarPanelView(frame: NSRect(x: 0, y: 0, width: 1600, height: 57))
            controller.wirePanelView(view, slotIndex: 0)
            let cards = AgentCardsItem()
            cards.sessions = [
                CodingAgentSession(kind: .pi, state: .needsInfo, label: "x", cwd: nil, pid: 1, source: .report, host: nil),
            ]
            view.setLeadingItems([cards])
            check(
                view.onClockClicked != nil && view.onClockFrameChanged != nil
                    && cards.isPlaced && cards.frame == NSRect(x: 614, y: 0, width: 178, height: 57),
                "wiring installs the bar view's two callbacks and places its leading item left of the clock"
            )
            wired = view
        }
        check(wired == nil, "a rebuilt bar releases the view it stopped showing")
    }
}
