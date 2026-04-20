const DEFAULT_URL = "http://127.0.0.1:8900/v1/chat/completions";
const DEFAULT_MODEL = "gemma-agent";
const MAX_CONTEXT_CHARS = 18000;

function asObject(value) {
  return value && typeof value === "object" && !Array.isArray(value) ? value : {};
}

function asString(value, fallback = "") {
  return typeof value === "string" && value.trim().length > 0 ? value.trim() : fallback;
}

function asBoolean(value, fallback = false) {
  return typeof value === "boolean" ? value : fallback;
}

function truncate(value, maxChars = MAX_CONTEXT_CHARS) {
  return value.length > maxChars
    ? `${value.slice(0, maxChars)}\n...[truncated ${value.length - maxChars} chars]`
    : value;
}

function buildHeaders(config) {
  const headers = {
    "content-type": "application/json",
    ...asObject(config.headers),
  };
  const apiKey = asString(config.apiKey);
  if (apiKey && !headers.authorization && !headers.Authorization) {
    headers.authorization = `Bearer ${apiKey}`;
  }
  return headers;
}

function issueIdFromContext(context) {
  return (
    asString(context.issueId) ||
    asString(asObject(context.paperclipWake).issue?.id) ||
    asString(context.taskId)
  );
}

function buildMessages(ctx, config) {
  const context = asObject(ctx.context);
  const wake = asObject(context.paperclipWake);
  const issue = asObject(wake.issue);
  const comments = Array.isArray(wake.comments) ? wake.comments : [];
  const contextJson = truncate(JSON.stringify(context, null, 2));
  const systemPrompt =
    asString(config.systemPrompt) ||
    [
      "You are a Paperclip agent connected through Nanobot.",
      "Use the wake context to decide what work is needed.",
      "If the task is informational, answer directly.",
      "If the task requires action and your Nanobot runtime has tools, perform the action and summarize the result.",
      "Be concise and include blockers or missing information explicitly.",
    ].join(" ");

  const summary = [
    "Instruction:",
    systemPrompt,
    "",
    "Wake summary:",
    `Agent: ${ctx.agent?.name ?? ctx.agent?.id ?? "unknown"}`,
    `Run ID: ${ctx.runId}`,
    issue.id ? `Issue: ${issue.identifier ?? issue.id} - ${issue.title ?? ""}` : null,
    wake.reason ? `Wake reason: ${wake.reason}` : null,
    comments.length > 0 ? `Recent comments: ${comments.length}` : null,
  ]
    .filter(Boolean)
    .join("\n");

  return [
    {
      role: "user",
      content: `${summary}\n\nPaperclip context JSON:\n${contextJson}`,
    },
  ];
}

async function postIssueComment(ctx, config, content) {
  if (!asBoolean(config.postIssueComment, true)) return;
  if (!ctx.authToken) return;

  const context = asObject(ctx.context);
  const issueId = issueIdFromContext(context);
  if (!issueId) return;

  const apiBase = asString(config.paperclipApiUrl) || process.env.PAPERCLIP_API_URL || "http://127.0.0.1:3100";
  const url = `${apiBase.replace(/\/+$/, "")}/api/issues/${encodeURIComponent(issueId)}/comments`;
  const body = asString(config.commentPrefix)
    ? `${asString(config.commentPrefix)}\n\n${content}`
    : content;

  const res = await fetch(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `Bearer ${ctx.authToken}`,
    },
    body: JSON.stringify({ body }),
  });

  if (!res.ok) {
    const text = await res.text().catch(() => "");
    await ctx.onLog?.(
      "stderr",
      `[nanobot] Failed to post issue comment: HTTP ${res.status}${text ? ` ${text}` : ""}\n`,
    );
  }
}

async function execute(ctx) {
  const config = asObject(ctx.config);
  const url = asString(config.url, DEFAULT_URL);
  const model = asString(config.model, DEFAULT_MODEL);
  const timeoutMs = Number.isFinite(Number(config.timeoutMs)) ? Number(config.timeoutMs) : 300000;
  const controller = new AbortController();
  const timer = timeoutMs > 0 ? setTimeout(() => controller.abort(), timeoutMs) : null;

  await ctx.onMeta?.({
    adapterType: "nanobot_chat",
    endpoint: url,
    model,
  });
  await ctx.onLog?.("stdout", `[nanobot] Sending Paperclip wake context to ${url} (model=${model})\n`);

  try {
    const res = await fetch(url, {
      method: "POST",
      headers: buildHeaders(config),
      signal: timer ? controller.signal : undefined,
      body: JSON.stringify({
        model,
        messages: buildMessages(ctx, config),
        stream: false,
        temperature: Number.isFinite(Number(config.temperature)) ? Number(config.temperature) : 0.2,
      }),
    });

    const text = await res.text();
    if (!res.ok) {
      throw new Error(`Nanobot chat completion failed with HTTP ${res.status}: ${text}`);
    }

    const json = JSON.parse(text);
    const content = asString(json?.choices?.[0]?.message?.content);
    if (!content) {
      throw new Error("Nanobot chat completion returned no assistant content");
    }

    await ctx.onLog?.("stdout", `[nanobot] Assistant response:\n${content}\n`);
    await postIssueComment(ctx, config, content);

    return {
      exitCode: 0,
      signal: null,
      timedOut: false,
      summary: `Nanobot ${model}`,
      resultJson: {
        model: json.model ?? model,
        usage: json.usage ?? null,
        content,
      },
    };
  } finally {
    if (timer) clearTimeout(timer);
  }
}

async function listModels(config = {}) {
  const url = new URL(asString(config.url, DEFAULT_URL));
  url.pathname = url.pathname.replace(/\/chat\/completions$/, "/models");
  try {
    const res = await fetch(url, { headers: buildHeaders(config) });
    if (!res.ok) return [];
    const json = await res.json();
    const data = Array.isArray(json.data) ? json.data : [];
    return data.map((model) => ({
      id: String(model.id),
      label: String(model.id),
      provider: "nanobot",
    }));
  } catch {
    return [];
  }
}

async function testEnvironment(ctx) {
  const config = asObject(ctx.config);
  const url = asString(config.url, DEFAULT_URL);
  const model = asString(config.model, DEFAULT_MODEL);
  const checks = [];

  try {
    new URL(url);
    checks.push({ code: "nanobot_url_valid", level: "info", message: `Endpoint: ${url}` });
  } catch {
    checks.push({ code: "nanobot_url_invalid", level: "error", message: `Invalid endpoint: ${url}` });
  }

  const models = await listModels(config);
  if (models.length === 0) {
    checks.push({
      code: "nanobot_models_unavailable",
      level: "warn",
      message: "Could not list Nanobot models.",
    });
  } else if (models.some((entry) => entry.id === model)) {
    checks.push({ code: "nanobot_model_available", level: "info", message: `Model available: ${model}` });
  } else {
    checks.push({
      code: "nanobot_model_missing",
      level: "error",
      message: `Configured model '${model}' was not returned by Nanobot.`,
    });
  }

  return {
    adapterType: ctx.adapterType,
    status: checks.some((check) => check.level === "error")
      ? "fail"
      : checks.some((check) => check.level === "warn")
        ? "warn"
        : "pass",
    checks,
    testedAt: new Date().toISOString(),
  };
}

export function createServerAdapter() {
  return {
    type: "nanobot_chat",
    execute,
    testEnvironment,
    listModels: () => listModels({}),
    models: [{ id: DEFAULT_MODEL, label: DEFAULT_MODEL, provider: "nanobot" }],
    supportsLocalAgentJwt: true,
    supportsInstructionsBundle: false,
    requiresMaterializedRuntimeSkills: false,
    agentConfigurationDoc: `# nanobot_chat agent configuration

Adapter: nanobot_chat

Calls a Nanobot OpenAI-compatible chat-completions endpoint and passes the Paperclip wake context as chat messages.

Core fields:
- url: chat-completions endpoint. Default: ${DEFAULT_URL}
- model: Nanobot model id. Default: ${DEFAULT_MODEL}
- headers: optional request headers
- apiKey: optional bearer token
- systemPrompt: optional system prompt override
- postIssueComment: boolean, default true
- paperclipApiUrl: optional Paperclip API base URL for posting issue comments
- timeoutMs: request timeout in milliseconds
`,
  };
}
