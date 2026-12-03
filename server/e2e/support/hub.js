// Ingest tokens and the hub uplink for journeys that need readings from the car.
const path = require('path');
const { execFileSync } = require('child_process');
const { expect } = require('@playwright/test');

const serverDir = path.join(__dirname, '..', '..');

// From the same task people use (run.sh exports DB_NAME); the raw token is the last line.
function ingestToken(name, device) {
  const out = execFileSync('mix', ['overlander.ingest_token.create', name, device], { cwd: serverDir, encoding: 'utf8' });
  return out.trim().split('\n').pop().trim();
}

// The hub uplink (contracts/README.md): Phoenix channels v2 over a WebSocket, token in the subprotocol.
async function hubUplink(baseURL, token, device) {
  const url = `${baseURL.replace(/^http/, 'ws')}/hub/websocket?vsn=2.0.0`;
  const ws = new WebSocket(url, ['phoenix', `base64url.bearer.phx.${Buffer.from(token).toString('base64url')}`]);
  const waiting = new Map();
  let ref = 0;
  // Restart requests from the server (ADR 0023), answered by `answerRestarts`.
  const restarts = [];
  let answer = null;
  ws.addEventListener('message', (e) => {
    const [, msgRef, , event, payload] = JSON.parse(e.data);
    if (event === 'phx_reply' && waiting.has(msgRef)) waiting.get(msgRef)(payload);
    if (event === 'restart') {
      restarts.push(payload);
      if (answer) push('restart_reply', { v: 1, id: payload.id, result: answer(payload) });
    }
  });
  await new Promise((resolve, reject) => {
    ws.addEventListener('open', resolve);
    ws.addEventListener('error', reject);
  });
  const push = (event, payload) =>
    new Promise((resolve) => {
      ref += 1;
      waiting.set(String(ref), resolve);
      ws.send(JSON.stringify(['1', String(ref), 'readings', event, payload]));
    });
  expect((await push('phx_join', {})).status).toBe('ok');

  const stream = `e2e${Date.now().toString(36)}`;
  let seq = 0;
  // One reading taken `secondsAgo` before now; resolves once the server stored it.
  async function send(source, type, data, secondsAgo = 0) {
    seq += 1;
    const reply = await push('reading', {
      v: 1,
      source,
      device,
      stream,
      ts: new Date(Date.now() - secondsAgo * 1000).toISOString(),
      seq,
      type,
      data,
    });
    expect(reply.status).toBe('ok');
  }
  return {
    send,
    heartbeatAgo: (secondsAgo) => send('hub', 'heartbeat', { active_collector: true, queue_depth: 0 }, secondsAgo),
    // Requests received so far, and how to answer the next ones: a function of the
    // request returning "ok", "unknown_source" or "refused" (none: no answer).
    restarts,
    answerRestarts: (fn) => {
      answer = fn;
    },
    close: () => ws.close(),
  };
}

module.exports = { ingestToken, hubUplink };
