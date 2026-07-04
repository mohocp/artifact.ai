#!/usr/bin/env node
/**
 * @dataecho/mcp — stdio bridge to the DataEcho remote MCP server.
 *
 * Zero dependencies: reads newline-delimited JSON-RPC from stdin, forwards
 * each message to the platform's Streamable-HTTP MCP endpoint, and writes
 * responses to stdout. The tool set therefore always matches the platform —
 * there is exactly one server implementation, hosted at dataecho.ai/mcp.
 *
 * Auth (optional — anonymous publishing works without it), first match wins:
 *   1. DATAECHO_API_KEY / ARTIFACT_API_KEY env var
 *   2. ~/.artifact/credentials (single-line API key file)
 * Endpoint override: DATAECHO_MCP_URL (default https://dataecho.ai/mcp).
 */
"use strict";

const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const readline = require("node:readline");

const ENDPOINT = process.env.DATAECHO_MCP_URL || "https://dataecho.ai/mcp";
const VERSION = require("./package.json").version;

function apiKey() {
  const env = process.env.DATAECHO_API_KEY || process.env.ARTIFACT_API_KEY;
  if (env && env.trim()) return env.trim();
  try {
    const v = fs.readFileSync(path.join(os.homedir(), ".artifact", "credentials"), "utf8").trim();
    if (v) return v;
  } catch {
    /* no credentials file — anonymous mode */
  }
  return null;
}

function writeMessage(msg) {
  process.stdout.write(JSON.stringify(msg) + "\n");
}

async function forward(msg) {
  const headers = {
    "content-type": "application/json",
    accept: "application/json",
    "user-agent": `dataecho-mcp-stdio/${VERSION}`,
  };
  const key = apiKey();
  if (key) headers.authorization = `Bearer ${key}`;

  const res = await fetch(ENDPOINT, { method: "POST", headers, body: JSON.stringify(msg) });
  if (res.status === 202) return; // notification accepted, nothing to emit
  const text = await res.text();
  let data;
  try {
    data = JSON.parse(text);
  } catch {
    throw new Error(`endpoint returned ${res.status}: ${text.slice(0, 200)}`);
  }
  if (Array.isArray(data)) data.forEach(writeMessage);
  else writeMessage(data);
}

const rl = readline.createInterface({ input: process.stdin, terminal: false });
let queue = Promise.resolve();

rl.on("line", (line) => {
  const trimmed = line.trim();
  if (!trimmed) return;
  let msg;
  try {
    msg = JSON.parse(trimmed);
  } catch {
    writeMessage({ jsonrpc: "2.0", id: null, error: { code: -32700, message: "Parse error" } });
    return;
  }
  // Serialize forwarding to preserve response ordering per the stdio transport.
  queue = queue.then(() =>
    forward(msg).catch((e) => {
      const id = msg && !Array.isArray(msg) ? (msg.id ?? null) : null;
      if (msg && msg.method && (msg.id === undefined || msg.id === null)) return; // dropped notification
      writeMessage({
        jsonrpc: "2.0",
        id,
        error: { code: -32000, message: `dataecho endpoint unreachable: ${e.message}` },
      });
    }),
  );
});

rl.on("close", () => {
  queue.then(() => process.exit(0));
});
