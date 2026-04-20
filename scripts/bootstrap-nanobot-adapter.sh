#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ADAPTER_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

PAPERCLIP_API_URL="${PAPERCLIP_API_URL:-http://127.0.0.1:3100/api}"
NANOBOT_URL="${NANOBOT_URL:-http://127.0.0.1:8900/v1/chat/completions}"
NANOBOT_MODEL="${NANOBOT_MODEL:-gemma-agent}"
AGENT_NAME="${AGENT_NAME:-Nanobot}"
AGENT_TITLE="${AGENT_TITLE:-Local Nanobot Agent}"
COMPANY_ID="${COMPANY_ID:-}"
POST_ISSUE_COMMENT="${POST_ISSUE_COMMENT:-true}"
ENABLE_HEARTBEAT="${ENABLE_HEARTBEAT:-false}"
CAN_CREATE_AGENTS="${CAN_CREATE_AGENTS:-}"

tmp_files=()
cleanup() {
  if ((${#tmp_files[@]} > 0)); then
    rm -f "${tmp_files[@]}"
  fi
}
trap cleanup EXIT

tmp_json() {
  local file
  file="$(mktemp)"
  tmp_files+=("$file")
  printf '%s\n' "$file"
}

curl_args=(-fsS)
if [[ -n "${PAPERCLIP_API_KEY:-}" ]]; then
  curl_args+=(-H "authorization: Bearer ${PAPERCLIP_API_KEY}")
fi

api_get() {
  curl "${curl_args[@]}" "$PAPERCLIP_API_URL/$1"
}

api_post_file() {
  local path="$1"
  local body_file="$2"
  curl "${curl_args[@]}" -X POST "$PAPERCLIP_API_URL/$path" \
    -H 'content-type: application/json' \
    --data-binary "@$body_file"
}

api_patch_file() {
  local path="$1"
  local body_file="$2"
  curl "${curl_args[@]}" -X PATCH "$PAPERCLIP_API_URL/$path" \
    -H 'content-type: application/json' \
    --data-binary "@$body_file"
}

json_get_first_company_id='
const fs = require("node:fs");
const companies = JSON.parse(fs.readFileSync(0, "utf8"));
const company = Array.isArray(companies) ? companies[0] : null;
if (!company?.id) process.exit(1);
process.stdout.write(company.id);
'

json_get_agent_id='
const fs = require("node:fs");
const name = process.env.AGENT_NAME.toLowerCase();
const agents = JSON.parse(fs.readFileSync(0, "utf8"));
const agent = Array.isArray(agents) ? agents.find((entry) => String(entry.name || "").toLowerCase() === name) : null;
if (agent?.id) process.stdout.write(agent.id);
'

echo "Installing adapter from $ADAPTER_DIR"
install_body="$(tmp_json)"
ADAPTER_DIR="$ADAPTER_DIR" node >"$install_body" <<'NODE'
const body = {
  packageName: process.env.ADAPTER_DIR,
  isLocalPath: true,
};
process.stdout.write(JSON.stringify(body));
NODE
install_result="$(tmp_json)"
api_post_file "adapters/install" "$install_body" >"$install_result" || {
  echo "Install endpoint failed; trying reload for existing adapter..." >&2
  api_post_file "adapters/nanobot_chat/reload" "$install_body" >"$install_result"
}
cat "$install_result"
echo

if [[ -z "$COMPANY_ID" ]]; then
  COMPANY_ID="$(api_get "companies" | node -e "$json_get_first_company_id")"
fi
echo "Using company: $COMPANY_ID"

agents_json="$(tmp_json)"
api_get "companies/$COMPANY_ID/agents" >"$agents_json"
AGENT_ID="$(AGENT_NAME="$AGENT_NAME" node -e "$json_get_agent_id" <"$agents_json")"

agent_body="$(tmp_json)"
AGENT_NAME="$AGENT_NAME" \
AGENT_TITLE="$AGENT_TITLE" \
NANOBOT_URL="$NANOBOT_URL" \
NANOBOT_MODEL="$NANOBOT_MODEL" \
PAPERCLIP_API_URL="$PAPERCLIP_API_URL" \
POST_ISSUE_COMMENT="$POST_ISSUE_COMMENT" \
ENABLE_HEARTBEAT="$ENABLE_HEARTBEAT" \
node >"$agent_body" <<'NODE'
const postIssueComment = process.env.POST_ISSUE_COMMENT === "true";
const heartbeatEnabled = process.env.ENABLE_HEARTBEAT === "true";
const apiBase = process.env.PAPERCLIP_API_URL.replace(/\/api\/?$/, "");
const body = {
  name: process.env.AGENT_NAME,
  role: "general",
  title: process.env.AGENT_TITLE,
  adapterType: "nanobot_chat",
  adapterConfig: {
    url: process.env.NANOBOT_URL,
    model: process.env.NANOBOT_MODEL,
    postIssueComment,
    paperclipApiUrl: apiBase,
  },
  runtimeConfig: {
    heartbeat: {
      enabled: heartbeatEnabled,
      intervalSec: 300,
      wakeOnDemand: true,
      maxConcurrentRuns: 1,
    },
  },
  budgetMonthlyCents: 0,
  metadata: {
    source: "nanobot",
    endpoint: process.env.NANOBOT_URL,
  },
};
process.stdout.write(JSON.stringify(body));
NODE

if [[ -n "$AGENT_ID" ]]; then
  echo "Updating existing agent $AGENT_ID"
  api_patch_file "agents/$AGENT_ID?companyId=$COMPANY_ID" "$agent_body"
else
  echo "Creating agent $AGENT_NAME"
  created_agent="$(tmp_json)"
  api_post_file "companies/$COMPANY_ID/agents" "$agent_body" >"$created_agent"
  cat "$created_agent"
  AGENT_ID="$(node -e 'const fs=require("node:fs"); const agent=JSON.parse(fs.readFileSync(0,"utf8")); if (agent.id) process.stdout.write(agent.id);' <"$created_agent")"
fi
echo

if [[ -n "$AGENT_ID" && -n "$CAN_CREATE_AGENTS" ]]; then
  permissions_body="$(tmp_json)"
  CAN_CREATE_AGENTS="$CAN_CREATE_AGENTS" node >"$permissions_body" <<'NODE'
const body = {
  canCreateAgents: process.env.CAN_CREATE_AGENTS === "true",
};
process.stdout.write(JSON.stringify(body));
NODE
  echo "Setting agent permissions for $AGENT_ID"
  api_patch_file "agents/$AGENT_ID/permissions?companyId=$COMPANY_ID" "$permissions_body"
  echo
fi

test_body="$(tmp_json)"
NANOBOT_URL="$NANOBOT_URL" NANOBOT_MODEL="$NANOBOT_MODEL" node >"$test_body" <<'NODE'
const body = {
  adapterConfig: {
    url: process.env.NANOBOT_URL,
    model: process.env.NANOBOT_MODEL,
  },
};
process.stdout.write(JSON.stringify(body));
NODE

echo "Testing nanobot_chat adapter"
api_post_file "companies/$COMPANY_ID/adapters/nanobot_chat/test-environment" "$test_body"
echo

echo "Done."
