// server/hosted-llm/test/upstream.test.ts
import { describe, it, expect } from 'vitest';
import {
  DisallowedModelError,
  ESTIMATED_IMAGE_TOKENS,
  MAX_ALLOWED_MAX_TOKENS,
  SseUsageTracker,
  estimateInputTokens,
  extractTokenCount,
  forwardMessages,
  resolveAllowedModel,
  validateMaxTokens,
} from '../src/upstream';
import type { Env } from '../src/types';

const mockEnv = (overrides: Partial<Env> = {}): Env => ({
  DB: undefined as unknown as D1Database,
  STRIPE_SECRET_KEY: 'sk_test',
  STRIPE_WEBHOOK_SECRET: 'whsec_test',
  ANTHROPIC_API_KEY: 'sk-ant-test',
  ANTHROPIC_BASE_URL: 'https://api.example.test',
  UPSTREAM_MODE: 'anthropic',
  ...overrides,
});

describe('forwardMessages', () => {
  it('injects x-api-key and forwards body verbatim for allowed models', async () => {
    const fetchMock = async (_input: RequestInfo | URL, init?: RequestInit) => {
      const headers = new Headers(init?.headers);
      expect(headers.get('x-api-key')).toBe('sk-ant-test');
      expect(headers.get('anthropic-version')).toBe('2023-06-01');
      const body = JSON.parse(init?.body as string);
      expect(body.model).toBe('claude-sonnet-4-6');
      return new Response(JSON.stringify({ usage: { input_tokens: 10, output_tokens: 20 } }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      });
    };
    const res = await forwardMessages(
      { model: 'claude-sonnet-4-6', max_tokens: 10, messages: [] },
      mockEnv(),
      fetchMock as unknown as typeof fetch,
    );
    expect(res.status).toBe(200);
    const payload = (await res.json()) as { usage: { output_tokens: number } };
    expect(payload.usage.output_tokens).toBe(20);
  });

  it('rewrites still_life:fast alias to claude-haiku-4-5', async () => {
    let seenModel = '';
    const fetchMock = async (_: RequestInfo | URL, init?: RequestInit) => {
      seenModel = JSON.parse(init?.body as string).model;
      return new Response(JSON.stringify({ usage: { input_tokens: 1, output_tokens: 1 } }));
    };
    await forwardMessages(
      { model: 'still_life:fast', max_tokens: 10, messages: [] },
      mockEnv(),
      fetchMock as unknown as typeof fetch,
    );
    expect(seenModel).toBe('claude-haiku-4-5');
  });

  it('throws DisallowedModelError and never calls fetch for unknown models', async () => {
    let called = false;
    const fetchMock = async () => {
      called = true;
      return new Response('{}');
    };
    await expect(
      forwardMessages(
        { model: 'claude-opus-4-6', max_tokens: 10, messages: [] },
        mockEnv(),
        fetchMock as unknown as typeof fetch,
      ),
    ).rejects.toThrow(DisallowedModelError);
    expect(called).toBe(false);
  });
});

describe('resolveAllowedModel', () => {
  it('resolves aliases and canonical allowlisted models', () => {
    expect(resolveAllowedModel('still_life:fast')).toBe('claude-haiku-4-5');
    expect(resolveAllowedModel('still_life:smart')).toBe('claude-sonnet-4-6');
    expect(resolveAllowedModel('claude-haiku-4-5')).toBe('claude-haiku-4-5');
    expect(resolveAllowedModel('claude-sonnet-4-6')).toBe('claude-sonnet-4-6');
  });

  it('rejects unknown, empty, non-string, and prototype-property model names', () => {
    for (const bad of [
      'claude-opus-4-6',
      'gpt-4o',
      '',
      'toString',
      '__proto__',
      'constructor',
      null,
      undefined,
      123,
    ]) {
      expect(resolveAllowedModel(bad)).toBeNull();
    }
  });
});

describe('validateMaxTokens', () => {
  it('accepts bounded positive integers', () => {
    expect(validateMaxTokens(1)).toBe(1);
    expect(validateMaxTokens(500)).toBe(500);
    expect(validateMaxTokens(MAX_ALLOWED_MAX_TOKENS)).toBe(MAX_ALLOWED_MAX_TOKENS);
  });

  it('rejects zero, negative, float, NaN, Infinity, oversized, and non-number values', () => {
    for (const bad of [
      0,
      -1,
      -5000,
      1.5,
      Number.NaN,
      Number.POSITIVE_INFINITY,
      Number.NEGATIVE_INFINITY,
      MAX_ALLOWED_MAX_TOKENS + 1,
      '100',
      null,
      undefined,
      {},
    ]) {
      expect(validateMaxTokens(bad)).toBeNull();
    }
  });
});

describe('estimateInputTokens', () => {
  it('returns 0 for empty messages with no system or tools', () => {
    expect(estimateInputTokens({ model: 'still_life:fast', max_tokens: 10, messages: [] })).toBe(0);
  });

  it('estimates system, text messages, image blocks, document blocks, and tools', () => {
    const body = {
      system: 'You are a helpful appraiser.',
      messages: [
        {
          role: 'user',
          content: [
            { type: 'image', source: { type: 'base64', media_type: 'image/jpeg', data: 'AAAA' } },
            { type: 'text', text: 'a'.repeat(300) },
          ],
        },
      ],
      tools: [{ type: 'web_search_20250305', name: 'web_search' }],
    };
    const est = estimateInputTokens(body);
    expect(est).toBeGreaterThanOrEqual(ESTIMATED_IMAGE_TOKENS + 100);
  });
});

describe('extractTokenCount and SseUsageTracker', () => {
  it('extractTokenCount sums input, cache, and output tokens and ignores negative numbers', () => {
    expect(
      extractTokenCount({
        usage: {
          input_tokens: 100,
          cache_creation_input_tokens: 25,
          cache_read_input_tokens: 15,
          output_tokens: 60,
        },
      }),
    ).toBe(200);
    expect(extractTokenCount({ usage: { input_tokens: -50, output_tokens: 10 } })).toBe(10);
  });

  it('SseUsageTracker parses chunk-split message_start and cumulative message_delta frames', () => {
    const tracker = new SseUsageTracker();
    const sse =
      'event: message_start\n' +
      'data: {"type":"message_start","message":{"id":"msg_1","usage":{"input_tokens":140,"output_tokens":1}}}\n\n' +
      'event: message_delta\n' +
      'data: {"type":"message_delta","usage":{"output_tokens":35}}\n\n' +
      'event: message_delta\n' +
      'data: {"type":"message_delta","usage":{"output_tokens":60}}\n\n' +
      'event: message_stop\n' +
      'data: {"type":"message_stop"}\n\n';

    // Feed 7 bytes at a time to split lines and JSON payloads arbitrarily.
    for (let i = 0; i < sse.length; i += 7) {
      tracker.feed(sse.slice(i, i + 7));
    }
    tracker.finish();

    expect(tracker.resolveTotalTokens(500)).toBe(200);
  });

  it('SseUsageTracker keeps conservative reservation when stream ends before message_delta', () => {
    const tracker = new SseUsageTracker();
    tracker.feed(
      'event: message_start\ndata: {"type":"message_start","message":{"usage":{"input_tokens":120,"output_tokens":1}}}\n\n',
    );
    tracker.finish();

    // Only message_start arrived: never refund below reserved, but still capture input overages.
    expect(tracker.resolveTotalTokens(500)).toBe(500);
    expect(tracker.resolveTotalTokens(50)).toBe(121);
  });
});
