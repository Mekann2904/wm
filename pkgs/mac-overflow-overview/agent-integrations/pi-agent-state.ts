import os from "node:os";
import path from "node:path";
import fs from "node:fs";

export type ReportedState = "working" | "idle" | "needs-info" | "ready-for-human";

export type BaseState = Exclude<ReportedState, "needs-info">;

export type AgentEvent =
  | { type: "session_start" }
  | { type: "agent_start" }
  | { type: "turn_start" }
  | { type: "agent_settled" }
  | { type: "session_shutdown" }
  | { type: "ask_tool_start" }
  | { type: "ask_tool_end" }
  | { type: "ui_prompt_start" }
  | { type: "ui_prompt_end" };

export type AgentReportState = {
  base: BaseState;
  ranTurn: boolean;
  askToolActive: boolean;
  uiPromptActive: boolean;
};

export type AgentWrite = ReportedState | "release" | null;

export type AgentReportStep = {
  state: AgentReportState;
  write: AgentWrite;
};

export function initialAgentReportState(): AgentReportState {
  return {
    base: "idle",
    ranTurn: false,
    askToolActive: false,
    uiPromptActive: false,
  };
}

function derived(state: AgentReportState): ReportedState {
  return state.askToolActive || state.uiPromptActive ? "needs-info" : state.base;
}

export function nextAgentReport(
  state: AgentReportState,
  event: AgentEvent,
): AgentReportStep {
  switch (event.type) {
    case "session_start":
      return { state: initialAgentReportState(), write: "idle" };
    case "agent_start":
    case "turn_start":
      return {
        state: { ...state, base: "working", ranTurn: true },
        write: "working",
      };
    case "ask_tool_start":
      return {
        state: { ...state, askToolActive: true },
        write: "needs-info",
      };
    case "ask_tool_end": {
      const next = { ...state, askToolActive: false };
      return { state: next, write: derived(next) };
    }
    case "ui_prompt_start":
      return {
        state: { ...state, uiPromptActive: true },
        write: "needs-info",
      };
    case "ui_prompt_end": {
      const next = { ...state, uiPromptActive: false };
      return { state: next, write: derived(next) };
    }
    case "agent_settled":
      return {
        state: { ...state, base: state.ranTurn ? "ready-for-human" : "idle", ranTurn: false },
        write: state.ranTurn ? "ready-for-human" : "idle",
      };
    case "session_shutdown":
      return { state, write: "release" };
  }
}

export const STALE_RECORD_MS = 24 * 60 * 60 * 1000;

export function shouldSweepRecord(pidAlive: boolean, ageMs: number): boolean {
  return !pidAlive && ageMs > STALE_RECORD_MS;
}

type PiEventApi = {
  on(
    event:
      | "session_start"
      | "agent_start"
      | "turn_start"
      | "agent_settled"
      | "session_shutdown"
      | "ui_prompt_start"
      | "ui_prompt_end"
      | "tool_execution_start"
      | "tool_execution_end",
    handler: (payload: unknown) => void,
  ): void;
};

const ASK_USER_QUESTION_TOOL = "ask_user_question";

function isAskUserQuestionCall(payload: unknown): boolean {
  return (
    typeof payload === "object" &&
    payload !== null &&
    "toolName" in payload &&
    typeof payload.toolName === "string" &&
    payload.toolName === ASK_USER_QUESTION_TOOL
  );
}

const STATE_DIR = path.join(
  os.homedir(),
  ".local/state/mac-overflow-overview/agents",
);
const RECORD = path.join(STATE_DIR, `${process.pid}.json`);

function writeRecord(state: ReportedState): void {
  try {
    fs.mkdirSync(STATE_DIR, { recursive: true });
    fs.writeFileSync(
      RECORD,
      JSON.stringify({
        agent: "pi",
        state,
        cwd: process.cwd(),
        updatedAt: Date.now(),
      }) + "\n",
    );
  } catch {
  }
}

function release(): void {
  try {
    fs.rmSync(RECORD, { force: true });
  } catch {
  }
}

function isNoSuchProcess(error: unknown): boolean {
  return (
    typeof error === "object" &&
    error !== null &&
    "code" in error &&
    error.code === "ESRCH"
  );
}

function isPidAlive(pid: number): boolean {
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    return !isNoSuchProcess(error);
  }
}

const PID_RECORD = /^\d+\.json$/;

function sweepStaleRecords(): void {
  try {
    const now = Date.now();
    for (const entry of fs.readdirSync(STATE_DIR)) {
      try {
        if (!PID_RECORD.test(entry)) continue;
        const recordPath = path.join(STATE_DIR, entry);
        const ageMs = now - fs.statSync(recordPath).mtimeMs;
        if (shouldSweepRecord(isPidAlive(Number.parseInt(entry, 10)), ageMs)) {
          fs.rmSync(recordPath, { force: true });
        }
      } catch {
      }
    }
  } catch {
  }
}

export default function piAgentState(pi: PiEventApi): void {
  let state = initialAgentReportState();

  const dispatch = (event: AgentEvent): void => {
    const step = nextAgentReport(state, event);
    state = step.state;
    if (step.write === "release") {
      release();
    } else if (step.write !== null) {
      writeRecord(step.write);
    }
  };

  pi.on("session_start", () => {
    dispatch({ type: "session_start" });
    sweepStaleRecords();
  });
  pi.on("agent_start", () => dispatch({ type: "agent_start" }));
  pi.on("turn_start", () => dispatch({ type: "turn_start" }));
  pi.on("agent_settled", () => dispatch({ type: "agent_settled" }));
  pi.on("session_shutdown", () => dispatch({ type: "session_shutdown" }));
  pi.on("ui_prompt_start", () => dispatch({ type: "ui_prompt_start" }));
  pi.on("ui_prompt_end", () => dispatch({ type: "ui_prompt_end" }));
  pi.on("tool_execution_start", (payload) => {
    if (isAskUserQuestionCall(payload)) {
      dispatch({ type: "ask_tool_start" });
    }
  });
  pi.on("tool_execution_end", (payload) => {
    if (isAskUserQuestionCall(payload)) {
      dispatch({ type: "ask_tool_end" });
    }
  });
}
