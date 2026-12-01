// server/hosted-llm/test/routes/messages.test.ts
import { describe, it, expect, beforeEach, afterEach, beforeAll, afterAll } from 'vitest';
import { setupServer } from 'msw/node';
import { http, HttpResponse } from 'msw';
import worker from '../../src/index';
import { makeTestDb } from '../fixtures/test-db';
import { createAccount, findAccountByBearerHash, tryReserveTokens } from '../../src/db/accounts';
import { hashBearer } from '../../src/auth';
import { MAX_ALLOWED_MAX_TOKENS } from '../../src/upstream';

const server = setupServer();
beforeAll(() => server.listen({ onUnhandledRequest: 'bypass' }));
afterAll(() => server.close());
beforeEach(() => {});
afterEach(() => server.resetHandlers());

const env = (db: D1Database) => ({
  DB: db,
  STRIPE_SECRET_KEY: '',
  STRIPE_WEBHOOK_SECRET: '',
  ANTHROPIC_API_KEY: 'sk-ant-test',
  ANTHROPIC_BASE_URL: 'https://api.anthropic.com',
  UPSTREAM_MODE: 'anthropic' as const,
});

const seed = async (db: D1Database, bearer: string, cap = 50000) => {
  return createAccount(db, {
    stripeCustomerId: `cus_${bearer}`,
    stripeSubscriptionId: `sub_${bearer}`,
    bearerHash: await hashBearer(bearer),
    tokensMonthCap: cap,
    monthResetAt: 1e12,
  });
};

describe('POST /v1/messages', () => {
  it('forwards request and increments tokens on success', async () => {
    server.use(
      http.post('https://api.anthropic.com/v1/messages', () =>
        HttpResponse.json({
          id: 'msg_1',
          content: [{ type: 'text', text: 'hi' }],
          usage: { input_tokens: 10, output_tokens: 20 },
        }),
      ),
    );
    const db = await makeTestDb();
    await seed(db, 'sl_live_x');
    const req = new Request('https://w/v1/messages', {
      method: 'POST',
      headers: { Authorization: 'Bearer sl_live_x', 'Content-Type': 'application/json' },
      body: JSON.stringify({ model: 'still_life:fast', max_tokens: 100, messages: [] }),
    });
    const res = await worker.fetch(req, env(db));
    expect(res.status).toBe(200);

    const acc = await findAccountByBearerHash(db, await hashBearer('sl_live_x'));
    expect(acc?.tokensUsedMonth).toBe(30);
  });

  it('rejects unknown or disallowed models with 400 and never calls upstream', async () => {
    let upstreamCalls = 0;
    server.use(
      http.post('https://api.anthropic.com/v1/messages', () => {
        upstreamCalls++;
        return HttpResponse.json({ usage: { input_tokens: 1, output_tokens: 1 } });
      }),
    );
    const db = await makeTestDb();
    await seed(db, 'sl_live_model', 5000);

    for (const model of ['claude-opus-4-6', 'gpt-4o', '', '__proto__', undefined]) {
      const req = new Request('https://w/v1/messages', {
        method: 'POST',
        headers: { Authorization: 'Bearer sl_live_model', 'Content-Type': 'application/json' },
        body: JSON.stringify({ model, max_tokens: 100, messages: [] }),
      });
      const res = await worker.fetch(req, env(db));
      expect(res.status).toBe(400);
      const body = (await res.json()) as { error: string };
      expect(body.error).toBe('invalid_model');
    }

    expect(upstreamCalls).toBe(0);
    const acc = await findAccountByBearerHash(db, await hashBearer('sl_live_model'));
    expect(acc?.tokensUsedMonth).toBe(0);
  });

  it('rejects negative, zero, float, oversized, and non-numeric max_tokens with 400 without deflating quota', async () => {
    let upstreamCalls = 0;
    server.use(
      http.post('https://api.anthropic.com/v1/messages', () => {
        upstreamCalls++;
        return HttpResponse.json({ usage: { input_tokens: 1, output_tokens: 1 } });
      }),
    );
    const db = await makeTestDb();
    const account = await seed(db, 'sl_live_maxtok', 5000);
    expect(await tryReserveTokens(db, account.idHash, 1200)).toBe(true);

    const badValues: unknown[] = [
      -1000,
      -1,
      0,
      12.5,
      MAX_ALLOWED_MAX_TOKENS + 1,
      1000000,
      '100',
      null,
      undefined,
    ];

    for (const bad of badValues) {
      const req = new Request('https://w/v1/messages', {
        method: 'POST',
        headers: { Authorization: 'Bearer sl_live_maxtok', 'Content-Type': 'application/json' },
        body: JSON.stringify({ model: 'still_life:fast', max_tokens: bad, messages: [] }),
      });
      const res = await worker.fetch(req, env(db));
      expect(res.status).toBe(400);
      const body = (await res.json()) as { error: string };
      expect(body.error).toBe('invalid_max_tokens');
    }

    expect(upstreamCalls).toBe(0);
    const acc = await findAccountByBearerHash(db, await hashBearer('sl_live_maxtok'));
    expect(acc?.tokensUsedMonth).toBe(1200);
  });

  it('returns 429 quota_exceeded when cap would be exceeded', async () => {
    const db = await makeTestDb();
    await seed(db, 'sl_live_y', 10);
    const req = new Request('https://w/v1/messages', {
      method: 'POST',
      headers: { Authorization: 'Bearer sl_live_y', 'Content-Type': 'application/json' },
      body: JSON.stringify({ model: 'still_life:fast', max_tokens: 100, messages: [] }),
    });
    const res = await worker.fetch(req, env(db));
    expect(res.status).toBe(429);
    const body = (await res.json()) as { error: string };
    expect(body.error).toBe('quota_exceeded');
  });

  it('reserves estimated input tokens + max_tokens so large text or image prompts with max_tokens=1 are blocked', async () => {
    let upstreamCalls = 0;
    server.use(
      http.post('https://api.anthropic.com/v1/messages', () => {
        upstreamCalls++;
        return HttpResponse.json({ usage: { input_tokens: 2000, output_tokens: 1 } });
      }),
    );
    const db = await makeTestDb();
    await seed(db, 'sl_live_bigprompt', 500);

    // Huge text prompt with tiny max_tokens=1 must exceed cap=500 before calling upstream.
    const bigTextReq = new Request('https://w/v1/messages', {
      method: 'POST',
      headers: { Authorization: 'Bearer sl_live_bigprompt', 'Content-Type': 'application/json' },
      body: JSON.stringify({
        model: 'still_life:smart',
        max_tokens: 1,
        system: 'x'.repeat(1200),
        messages: [{ role: 'user', content: 'y'.repeat(1200) }],
      }),
    });
    const bigTextRes = await worker.fetch(bigTextReq, env(db));
    expect(bigTextRes.status).toBe(429);

    // Image prompt with tiny max_tokens=1 must also exceed cap=500 before calling upstream.
    const imageReq = new Request('https://w/v1/messages', {
      method: 'POST',
      headers: { Authorization: 'Bearer sl_live_bigprompt', 'Content-Type': 'application/json' },
      body: JSON.stringify({
        model: 'claude-sonnet-4-6',
        max_tokens: 1,
        messages: [
          {
            role: 'user',
            content: [{ type: 'image', source: { type: 'base64', media_type: 'image/jpeg', data: 'AAAA' } }],
          },
        ],
      }),
    });
    const imageRes = await worker.fetch(imageReq, env(db));
    expect(imageRes.status).toBe(429);

    expect(upstreamCalls).toBe(0);
    const acc = await findAccountByBearerHash(db, await hashBearer('sl_live_bigprompt'));
    expect(acc?.tokensUsedMonth).toBe(0);
  });

  it('reconciles non-streaming overage and blocks subsequent requests once cap is reached', async () => {
    server.use(
      http.post('https://api.anthropic.com/v1/messages', () =>
        HttpResponse.json({
          id: 'msg_over',
          content: [{ type: 'text', text: 'done' }],
          usage: { input_tokens: 150, output_tokens: 50 },
        }),
      ),
    );
    const db = await makeTestDb();
    await seed(db, 'sl_live_over', 120);

    const firstReq = new Request('https://w/v1/messages', {
      method: 'POST',
      headers: { Authorization: 'Bearer sl_live_over', 'Content-Type': 'application/json' },
      body: JSON.stringify({ model: 'still_life:fast', max_tokens: 100, messages: [] }),
    });
    const firstRes = await worker.fetch(firstReq, env(db));
    expect(firstRes.status).toBe(200);

    const acc = await findAccountByBearerHash(db, await hashBearer('sl_live_over'));
    expect(acc?.tokensUsedMonth).toBe(200);

    const secondReq = new Request('https://w/v1/messages', {
      method: 'POST',
      headers: { Authorization: 'Bearer sl_live_over', 'Content-Type': 'application/json' },
      body: JSON.stringify({ model: 'still_life:fast', max_tokens: 1, messages: [] }),
    });
    const secondRes = await worker.fetch(secondReq, env(db));
    expect(secondRes.status).toBe(429);
  });

  it('two concurrent requests near the cap: exactly one wins, the other is 429', async () => {
    let upstreamCalls = 0;
    server.use(
      http.post('https://api.anthropic.com/v1/messages', () => {
        upstreamCalls++;
        return HttpResponse.json({
          id: 'msg_c',
          content: [{ type: 'text', text: 'ok' }],
          usage: { input_tokens: 5, output_tokens: 5 },
        });
      }),
    );
    const db = await makeTestDb();
    // Cap of 150 with max_tokens=100 each: only one of two concurrent reservations can fit.
    await seed(db, 'sl_live_race', 150);
    const mkReq = () =>
      new Request('https://w/v1/messages', {
        method: 'POST',
        headers: { Authorization: 'Bearer sl_live_race', 'Content-Type': 'application/json' },
        body: JSON.stringify({ model: 'still_life:fast', max_tokens: 100, messages: [] }),
      });

    const [r1, r2] = await Promise.all([worker.fetch(mkReq(), env(db)), worker.fetch(mkReq(), env(db))]);
    const statuses = [r1.status, r2.status].sort();
    expect(statuses).toEqual([200, 429]);
    // Critically: the rejected request must NOT have called upstream.
    expect(upstreamCalls).toBe(1);

    // Final usage = actual tokens for the winner (10), not the reserved 100.
    const acc = await findAccountByBearerHash(db, await hashBearer('sl_live_race'));
    expect(acc?.tokensUsedMonth).toBe(10);
  });

  it('reconciles streaming SSE message_start input_tokens and message_delta output_tokens before closing stream', async () => {
    const sseBody =
      'event: message_start\n' +
      'data: {"type":"message_start","message":{"id":"msg_s1","usage":{"input_tokens":120,"output_tokens":1}}}\n\n' +
      'event: content_block_delta\n' +
      'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"hi"}}\n\n' +
      'event: message_delta\n' +
      'data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":80}}\n\n' +
      'event: message_stop\n' +
      'data: {"type":"message_stop"}\n\n';

    // Split across tiny chunks to verify line buffering across chunk boundaries.
    const encoder = new TextEncoder();
    const bytes = encoder.encode(sseBody);
    const chunkedStream = new ReadableStream<Uint8Array>({
      start(controller) {
        for (let i = 0; i < bytes.length; i += 11) {
          controller.enqueue(bytes.slice(i, i + 11));
        }
        controller.close();
      },
    });

    server.use(
      http.post('https://api.anthropic.com/v1/messages', () =>
        new HttpResponse(chunkedStream, {
          status: 200,
          headers: { 'Content-Type': 'text/event-stream' },
        }),
      ),
    );
    const db = await makeTestDb();
    await seed(db, 'sl_live_stream_usage', 5000);
    const req = new Request('https://w/v1/messages', {
      method: 'POST',
      headers: { Authorization: 'Bearer sl_live_stream_usage', 'Content-Type': 'application/json' },
      body: JSON.stringify({
        model: 'still_life:fast',
        max_tokens: 500,
        stream: true,
        messages: [{ role: 'user', content: 'Hello there' }],
      }),
    });
    const res = await worker.fetch(req, env(db));
    expect(res.status).toBe(200);
    expect(res.headers.get('Content-Type')).toBe('text/event-stream');

    const text = await res.text();
    expect(text).toBe(sseBody);

    // Reconciliation must already be committed when res.text() completes: 120 + 80 = 200.
    const acc = await findAccountByBearerHash(db, await hashBearer('sl_live_stream_usage'));
    expect(acc?.tokensUsedMonth).toBe(200);
  });

  it('reconciles streaming SSE overages upward before closing and enforces cap on next call', async () => {
    const sseBody =
      'event: message_start\n' +
      'data: {"type":"message_start","message":{"id":"msg_s2","usage":{"input_tokens":300,"output_tokens":1}}}\n\n' +
      'event: message_delta\n' +
      'data: {"type":"message_delta","usage":{"output_tokens":150}}\n\n' +
      'event: message_stop\n' +
      'data: {"type":"message_stop"}\n\n';

    server.use(
      http.post('https://api.anthropic.com/v1/messages', () =>
        new HttpResponse(sseBody, {
          status: 200,
          headers: { 'Content-Type': 'text/event-stream' },
        }),
      ),
    );
    const db = await makeTestDb();
    await seed(db, 'sl_live_stream_over', 400);

    const res = await worker.fetch(
      new Request('https://w/v1/messages', {
        method: 'POST',
        headers: { Authorization: 'Bearer sl_live_stream_over', 'Content-Type': 'application/json' },
        body: JSON.stringify({ model: 'still_life:fast', max_tokens: 200, stream: true, messages: [] }),
      }),
      env(db),
    );
    expect(res.status).toBe(200);
    await res.text();

    const acc = await findAccountByBearerHash(db, await hashBearer('sl_live_stream_over'));
    expect(acc?.tokensUsedMonth).toBe(450);

    const next = await worker.fetch(
      new Request('https://w/v1/messages', {
        method: 'POST',
        headers: { Authorization: 'Bearer sl_live_stream_over', 'Content-Type': 'application/json' },
        body: JSON.stringify({ model: 'still_life:fast', max_tokens: 1, stream: true, messages: [] }),
      }),
      env(db),
    );
    expect(next.status).toBe(429);
  });

  it('passes streaming responses without usage frames through and keeps conservative reservation', async () => {
    const sseBody =
      'event: message_start\ndata: {"type":"message_start"}\n\n' +
      'event: content_block_delta\ndata: {"type":"content_block_delta","delta":{"text":"hi"}}\n\n' +
      'event: message_stop\ndata: {"type":"message_stop"}\n\n';
    server.use(
      http.post('https://api.anthropic.com/v1/messages', () =>
        new HttpResponse(sseBody, {
          status: 200,
          headers: { 'Content-Type': 'text/event-stream' },
        }),
      ),
    );
    const db = await makeTestDb();
    await seed(db, 'sl_live_stream', 5000);
    const req = new Request('https://w/v1/messages', {
      method: 'POST',
      headers: { Authorization: 'Bearer sl_live_stream', 'Content-Type': 'application/json' },
      body: JSON.stringify({
        model: 'still_life:fast',
        max_tokens: 500,
        stream: true,
        messages: [],
      }),
    });
    const res = await worker.fetch(req, env(db));
    expect(res.status).toBe(200);
    expect(res.headers.get('Content-Type')).toBe('text/event-stream');
    // Body must arrive unmodified: read it as text and verify SSE framing survived.
    const text = await res.text();
    expect(text).toContain('content_block_delta');
    expect(text).toContain('message_stop');

    // Conservative fallback: when upstream stream reports no usage frames,
    // keep the full reserved 500 charged.
    const acc = await findAccountByBearerHash(db, await hashBearer('sl_live_stream'));
    expect(acc?.tokensUsedMonth).toBe(500);
  });

  it('rolls back the reservation when upstream returns a non-2xx error (streaming and non-streaming)', async () => {
    server.use(
      http.post('https://api.anthropic.com/v1/messages', () =>
        HttpResponse.json({ type: 'error', error: { message: 'upstream down' } }, { status: 502 }),
      ),
    );
    const db = await makeTestDb();
    await seed(db, 'sl_live_fail', 1000);

    const nonStreamRes = await worker.fetch(
      new Request('https://w/v1/messages', {
        method: 'POST',
        headers: { Authorization: 'Bearer sl_live_fail', 'Content-Type': 'application/json' },
        body: JSON.stringify({ model: 'still_life:fast', max_tokens: 200, messages: [] }),
      }),
      env(db),
    );
    expect(nonStreamRes.status).toBe(502);

    const streamRes = await worker.fetch(
      new Request('https://w/v1/messages', {
        method: 'POST',
        headers: { Authorization: 'Bearer sl_live_fail', 'Content-Type': 'application/json' },
        body: JSON.stringify({ model: 'still_life:fast', max_tokens: 200, stream: true, messages: [] }),
      }),
      env(db),
    );
    expect(streamRes.status).toBe(502);

    const acc = await findAccountByBearerHash(db, await hashBearer('sl_live_fail'));
    // Reservation must be fully refunded so failed calls cost nothing.
    expect(acc?.tokensUsedMonth).toBe(0);
  });
});
