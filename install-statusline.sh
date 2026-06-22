#!/usr/bin/env bash
#
# Claude Code status line 설치 스크립트 (자체 포함 / 한 파일)
# ---------------------------------------------------------------
# 사용법: 새 PC로 이 파일 하나만 복사한 뒤 실행하세요.
#     bash install-statusline.sh
#
# 하는 일:
#   1) ~/.claude/statusline-command.js  파일을 생성
#   2) ~/.claude/settings.json 의 "statusLine" 키를 추가/갱신 (기존 설정은 보존)
#   3) command 경로를 이 PC의 $HOME 으로 자동 설정 (경로 하드코딩 문제 없음)
#
# 요구사항: node (status line 자체가 node 로 동작)

set -euo pipefail

CLAUDE_DIR="${HOME}/.claude"
SCRIPT_PATH="${CLAUDE_DIR}/statusline-command.js"
SETTINGS_PATH="${CLAUDE_DIR}/settings.json"

# --- 0. node 확인 ------------------------------------------------------------
if ! command -v node >/dev/null 2>&1; then
  echo "❌ node 를 찾을 수 없습니다. Node.js 를 먼저 설치하세요." >&2
  exit 1
fi

mkdir -p "$CLAUDE_DIR"

# --- 1. status line 스크립트 작성 -------------------------------------------
cat > "$SCRIPT_PATH" <<'STATUSLINE_JS_EOF'
#!/usr/bin/env node
// Claude Code status line
// Sections: 📁 dir, 🧠 context bar+%+tokens, 🤖 model+effort, 🌿 git branch,
//           rate limits, vim mode, PR status, session name, 💰 cost (>0 only)
// Pure Node (no jq dependency). Reads the status JSON from stdin.

const fs = require("fs");
const { execSync } = require("child_process");

let raw = "";
try {
  raw = fs.readFileSync(0, "utf8");
} catch (_) {}

let d = {};
try {
  d = JSON.parse(raw || "{}");
} catch (_) {}

// --- helpers ----------------------------------------------------------------
const RESET = "\x1b[0m";
const GREEN = "\x1b[32m";
const YELLOW = "\x1b[33m";
const RED = "\x1b[31m";
const DIM = "\x1b[2m";

const pick = (...vals) => vals.find((v) => v !== undefined && v !== null && v !== "");

// --- current directory (basename only) --------------------------------------
const cwd = pick(d.workspace?.current_dir, d.cwd, d.workspace?.project_dir);
const dirName = cwd ? cwd.split("/").filter(Boolean).pop() || cwd : "";

// --- model ------------------------------------------------------------------
const model = pick(d.model?.display_name, d.model?.id, "");
const modelId = pick(d.model?.id, d.model?.display_name, "").toLowerCase();

// --- effort -----------------------------------------------------------------
const effort = d.effort?.level || "";

// --- context usage % --------------------------------------------------------
// Use Claude Code's own context_window data — this matches the official
// /context meter exactly. The window size (e.g. 1M) is provided, so the
// percentage is correct regardless of which model/limit is active.
// Note: right after /clear, used_percentage / remaining_percentage arrive as
// null (not undefined), so guard with typeof — otherwise `100 - null` => 100.
const cw = d.context_window || {};
let usedPct;
if (typeof cw.used_percentage === "number") {
  usedPct = cw.used_percentage;
} else if (typeof cw.remaining_percentage === "number") {
  usedPct = 100 - cw.remaining_percentage;
} else if (cw.current_usage && cw.context_window_size) {
  const u = cw.current_usage;
  const used =
    (u.input_tokens || 0) +
    (u.cache_creation_input_tokens || 0) +
    (u.cache_read_input_tokens || 0) +
    (u.output_tokens || 0);
  usedPct = (used * 100) / cw.context_window_size;
}

// --- context token absolute values ------------------------------------------
const fmtK = (n) => {
  if (n >= 1_000_000) return (n / 1_000_000).toFixed(1).replace(/\.0$/, "") + "M";
  if (n >= 1_000) return Math.round(n / 1_000) + "k";
  return String(n);
};
let tokenLabel = "";
if (cw.context_window_size) {
  const usedTok = typeof cw.total_input_tokens === "number"
    ? cw.total_input_tokens
    : cw.current_usage
      ? (cw.current_usage.input_tokens || 0) +
        (cw.current_usage.cache_creation_input_tokens || 0) +
        (cw.current_usage.cache_read_input_tokens || 0) +
        (cw.current_usage.output_tokens || 0)
      : null;
  if (usedTok !== null) {
    tokenLabel = `${fmtK(usedTok)}/${fmtK(cw.context_window_size)}`;
  }
}

// --- cost -------------------------------------------------------------------
// Prefer the accurate, model-aware cost Claude Code supplies; otherwise
// estimate from cumulative tokens using per-model rates (USD per 1M tokens).
const RATES = {
  opus: { in: 15, out: 75 }, // Claude Opus 4.x
  sonnet: { in: 3, out: 15 }, // Claude Sonnet 4.x
  haiku: { in: 1, out: 5 }, // Claude Haiku 4.5
};
const rate = modelId.includes("opus")
  ? RATES.opus
  : modelId.includes("haiku")
  ? RATES.haiku
  : RATES.sonnet; // default: Sonnet pricing

let cost = pick(d.cost?.total_cost_usd);
if (cost === undefined) {
  const inTok = Number(pick(cw.total_input_tokens, 0)) || 0;
  const outTok = Number(pick(cw.total_output_tokens, 0)) || 0;
  cost = (inTok * rate.in + outTok * rate.out) / 1_000_000;
}

// --- git branch -------------------------------------------------------------
let branch = "";
if (cwd) {
  try {
    branch = execSync("git --no-optional-locks symbolic-ref --short HEAD", {
      cwd,
      stdio: ["ignore", "pipe", "ignore"],
    })
      .toString()
      .trim();
  } catch (_) {}
}

// --- rate limits ------------------------------------------------------------
const fiveHour = d.rate_limits?.five_hour;
const sevenDay = d.rate_limits?.seven_day;

// --- vim mode ---------------------------------------------------------------
const vimMode = d.vim?.mode || "";

// --- PR status --------------------------------------------------------------
const prNumber = d.pr?.number;
const prState = d.pr?.review_state || "";

// --- session name -----------------------------------------------------------
const sessionName = d.session_name || "";

// --- build sections ---------------------------------------------------------
// Line 1: identity / location / state
const line1 = [];
// Line 2: usage / metrics
const line2 = [];

// 1. current directory → line 1
if (dirName) line1.push(`📁  ${DIM}${dirName}${RESET}`);

// 2. model + effort → line 1
if (model) {
  const effortLabel = effort ? ` [${effort}]` : "";
  line1.push(`🤖  ${DIM}${model}${effortLabel}${RESET}`);
}

// 3. git branch → line 1
if (branch) line1.push(`🌿  ${DIM}${branch}${RESET}`);

// 4. vim mode → line 1
if (vimMode) line1.push(`⌨  ${DIM}${vimMode}${RESET}`);

// 5. PR status → line 1
if (prNumber !== undefined && prNumber !== null) {
  const stateLabel = prState ? ` (${prState})` : "";
  const color = prState === "changes_requested" ? RED : DIM;
  line1.push(`🔀  ${color}PR #${prNumber}${stateLabel}${RESET}`);
}

// 6. session name → line 1
if (sessionName) line1.push(`🏷  ${DIM}${sessionName}${RESET}`);

// 7. context bar + % + token absolute values → line 2
if (usedPct !== undefined && usedPct !== "") {
  const pct = Math.max(0, Math.min(100, Math.round(Number(usedPct))));
  const len = 10;
  const filled = Math.min(len, Math.round((pct * len) / 100));
  const bar = "█".repeat(filled) + "░".repeat(len - filled);
  const color = pct >= 80 ? RED : pct >= 50 ? YELLOW : GREEN;
  const tokSuffix = tokenLabel ? ` ${DIM}${tokenLabel}${RESET}` : "";
  line2.push(`🧠  ${color}${bar} ${pct}%${RESET}${tokSuffix}`);
}

// 8. rate limits → line 2
if (fiveHour && typeof fiveHour.used_percentage === "number") {
  const p = Math.round(fiveHour.used_percentage);
  const color = p >= 80 ? RED : p >= 50 ? YELLOW : DIM;
  let resetSuffix = "";
  const ra = fiveHour.resets_at;
  if (typeof ra === "number" && !isNaN(ra)) {
    const dt = new Date(ra * 1000);
    const hh = String(dt.getHours()).padStart(2, "0");
    const mm = String(dt.getMinutes()).padStart(2, "0");
    resetSuffix = ` ${DIM}(→${hh}:${mm})${RESET}`;
  }
  line2.push(`⏱  ${color}5h:${p}%${RESET}${resetSuffix}`);
}
if (sevenDay && typeof sevenDay.used_percentage === "number") {
  const p = Math.round(sevenDay.used_percentage);
  const color = p >= 80 ? RED : p >= 50 ? YELLOW : DIM;
  let resetSuffix = "";
  const ra = sevenDay.resets_at;
  if (typeof ra === "number" && !isNaN(ra)) {
    const dt = new Date(ra * 1000);
    const mo = String(dt.getMonth() + 1).padStart(2, "0");
    const dy = String(dt.getDate()).padStart(2, "0");
    const hh = String(dt.getHours()).padStart(2, "0");
    const mm = String(dt.getMinutes()).padStart(2, "0");
    resetSuffix = ` ${DIM}(→${mo}/${dy} ${hh}:${mm})${RESET}`;
  }
  line2.push(`📅  ${color}7d:${p}%${RESET}${resetSuffix}`);
}

// 9. cost (only when > 0) → line 2
if (cost !== undefined && Number(cost) > 0) {
  line2.push(`💰  ${DIM}$${Number(cost).toFixed(4)}${RESET}`);
}

// Output: only print lines that have content
const output = [line1, line2]
  .filter((parts) => parts.length > 0)
  .map((parts) => parts.join("  "))
  .join("\n");

process.stdout.write(output + "\n");
STATUSLINE_JS_EOF

chmod +x "$SCRIPT_PATH"
echo "✅ status line 스크립트 작성: $SCRIPT_PATH"

# --- 2. settings.json 의 statusLine 키 병합 ---------------------------------
# 기존 settings.json 이 있으면 백업 후, statusLine 키만 추가/갱신한다.
if [ -f "$SETTINGS_PATH" ]; then
  cp "$SETTINGS_PATH" "${SETTINGS_PATH}.bak"
  echo "🗂  기존 settings.json 백업: ${SETTINGS_PATH}.bak"
fi

node - "$SETTINGS_PATH" "$SCRIPT_PATH" <<'MERGE_JS_EOF'
const fs = require("fs");
const [settingsPath, scriptPath] = process.argv.slice(2);
let settings = {};
if (fs.existsSync(settingsPath)) {
  try {
    settings = JSON.parse(fs.readFileSync(settingsPath, "utf8") || "{}");
  } catch (e) {
    console.error("❌ 기존 settings.json 파싱 실패 (수동 확인 필요):", e.message);
    process.exit(1);
  }
}
settings.statusLine = { type: "command", command: `node ${scriptPath}` };
fs.writeFileSync(settingsPath, JSON.stringify(settings, null, 2) + "\n");
console.log("✅ settings.json 갱신:", settingsPath);
MERGE_JS_EOF

echo ""
echo "🎉 완료! Claude Code 를 재시작하면 status line 이 적용됩니다."
