// server/hosted-llm/src/upstream.ts
import type { Env } from './types';

export const ALLOWED_MODELS: Readonly<Record<string, string>> = Object.freeze({
  'still_life:fast': 'claude-haiku-4-5',
  'still_life:smart': 'claude-sonnet-4-6',
  'claude-haiku-4-5': 'claude-haiku-4-5',
  'claude-sonnet-4-6': 'claude-sonnet-4-6',
});

export const MIN_ALLOWED_MAX_TOKENS = 1;
export const MAX_ALLOWED_MAX_TOKENS = 8192;

export const ESTIMATED_IMAGE_TOKENS = 1600;
export const ESTIMATED_DOCUMENT_MIN_TOKENS = 1600;

const MESSAGE_OVERHEAD_TOKENS = 4;
const MAX_ESTIMATE_DEPTH = 8;
const UTF8_ENCODER = new TextEncoder();

export class DisallowedModelError extends Error {
  constructor(model: unknown) {
    super(`Disallowed model: ${String(model)}`);
    this.name = 'DisallowedModelError';
  }
}

export function resolveAllowedModel(model: unknown): string | null {
  if (typeof model !== 'string') return null;
  if (!Object.prototype.hasOwnProperty.call(ALLOWED_MODELS, model)) {
    return null;
  }
  return ALLOWED_MODELS[model];
}

export function validateMaxTokens(value: unknown): number | null {
  if (typeof value !== 'number' || !Number.isFinite(value) || !Number.isInteger(value)) {
    return null;
  }
  if (value < MIN_ALLOWED_MAX_TOKENS || value > MAX_ALLOWED_MAX_TOKENS) {
    return null;
  }
  return value;
}

export function estimateTextTokens(text: string): number {
  if (!text) return 0;
  return Math.ceil(UTF8_ENCODER.encode(text).length / 3);
}

function estimateContentBlockTokens(block: unknown, depth: number): number {
  if (typeof block === 'string') {
    return estimateTextTokens(block);
  }
  if (!block || typeof block !== 'object') {
    return 0;
  }
  if (depth > MAX_ESTIMATE_DEPTH) {
    return estimateTextTokens(JSON.stringify(block));
  }

  const obj = block as Record<string, unknown>;
  const type = obj.type;

  if (type === 'text' && typeof obj.text === 'string') {
    return estimateTextTokens(obj.text);
  }

  if (type === 'image') {
    return ESTIMATED_IMAGE_TOKENS;
  }

  if (type === 'document') {
    const source = obj.source as Record<string, unknown> | undefined;
    if (source && typeof source === 'object') {
      if (source.type === 'text' && typeof source.data === 'string') {
        return Math.max(1, estimateTextTokens(source.data));
      }
      if (source.type === 'base64' && typeof source.data === 'string') {
        return Math.max(ESTIMATED_DOCUMENT_MIN_TOKENS, Math.ceil(source.data.length / 4));
      }
    }
    return ESTIMATED_DOCUMENT_MIN_TOKENS;
  }

  if (type === 'tool_result') {
    return MESSAGE_OVERHEAD_TOKENS + estimateContentTokens(obj.content, depth + 1);
  }

  if (type === 'tool_use') {
    const nameTokens = typeof obj.name === 'string' ? estimateTextTokens(obj.name) : 0;
    const inputTokens = obj.input !== undefined ? estimateTextTokens(JSON.stringify(obj.input)) : 0;
    return MESSAGE_OVERHEAD_TOKENS + nameTokens + inputTokens;
  }

  return estimateTextTokens(JSON.stringify(obj));
}

function estimateContentTokens(content: unknown, depth: number): number {
  if (typeof content === 'string') {
    return estimateTextTokens(content);
  }
  if (Array.isArray(content)) {
    let total = 0;
    for (const item of content) {
      total += estimateContentBlockTokens(item, depth + 1);
    }
    return total;
  }
  if (content && typeof content === 'object') {
    return estimateContentBlockTokens(content, depth + 1);
  }
  return 0;
}

export function estimateInputTokens(body: Record<string, unknown>): number {
  let total = 0;

  if (typeof body.system === 'string') {
    total += estimateTextTokens(body.system);
  } else if (Array.isArray(body.system)) {
    total += estimateContentTokens(body.system, 0);
  }

  if (Array.isArray(body.messages)) {
    for (const msg of body.messages) {
      if (!msg || typeof msg !== 'object') continue;
      const m = msg as Record<string, unknown>;
      total += MESSAGE_OVERHEAD_TOKENS + estimateContentTokens(m.content, 0);
    }
  }

  if (Array.isArray(body.tools) && body.tools.length > 0) {
    total += estimateTextTokens(JSON.stringify(body.tools));
  }

  return total;
}

export async function forwardMessages(
  body: Record<string, unknown>,
  env: Env,
  fetchImpl: typeof fetch = fetch,
): Promise<Response> {
  const mappedModel = resolveAllowedModel(body.model);
  if (!mappedModel) {
    throw new DisallowedModelError(body.model);
  }
  const forwardBody = { ...body, model: mappedModel };

  return fetchImpl(`${env.ANTHROPIC_BASE_URL}/v1/messages`, {
    method: 'POST',
    headers: {
      'x-api-key': env.ANTHROPIC_API_KEY,
      'anthropic-version': '2023-06-01',
      'Content-Type': 'application/json',
    },
    body: JSON.stringify(forwardBody),
  });
}

export interface AnthropicUsage {
  input_tokens?: number;
  output_tokens?: number;
  cache_creation_input_tokens?: number;
  cache_read_input_tokens?: number;
  server_tool_use?: { web_search_requests?: number };
}

function toNonNegativeInt(value: unknown): number {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0) return 0;
  return Math.ceil(value);
}

function hasInputTokenFields(usage: AnthropicUsage): boolean {
  return (
    typeof usage.input_tokens === 'number' ||
    typeof usage.cache_creation_input_tokens === 'number' ||
    typeof usage.cache_read_input_tokens === 'number'
  );
}

function sumInputTokens(usage: AnthropicUsage): number {
  return (
    toNonNegativeInt(usage.input_tokens) +
    toNonNegativeInt(usage.cache_creation_input_tokens) +
    toNonNegativeInt(usage.cache_read_input_tokens)
  );
}

export function extractTokenCount(response: { usage?: AnthropicUsage }): number {
  const u = response.usage;
  if (!u) return 0;
  return sumInputTokens(u) + toNonNegativeInt(u.output_tokens);
}

export class SseUsageTracker {
  private buffer = '';
  private inputTokens = 0;
  private outputTokens = 0;
  private sawStartUsage = false;
  private sawDeltaUsage = false;

  feed(textChunk: string): void {
    this.buffer += textChunk;
    let newlineIdx = this.buffer.indexOf('\n');
    while (newlineIdx !== -1) {
      const line = this.buffer.slice(0, newlineIdx).replace(/\r$/, '');
      this.buffer = this.buffer.slice(newlineIdx + 1);
      this.processLine(line);
      newlineIdx = this.buffer.indexOf('\n');
    }
  }

  finish(): void {
    if (this.buffer.length > 0) {
      this.processLine(this.buffer.replace(/\r$/, ''));
      this.buffer = '';
    }
  }

  private processLine(line: string): void {
    if (!line.startsWith('data:')) return;
    const dataStr = line.slice(5).trim();
    if (!dataStr || dataStr === '[DONE]') return;

    let evt: Record<string, unknown>;
    try {
      const parsed = JSON.parse(dataStr);
      if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) return;
      evt = parsed as Record<string, unknown>;
    } catch {
      return;
    }

    if (evt.type === 'message_start') {
      const msg = evt.message as Record<string, unknown> | undefined;
      const usage = (msg?.usage ?? evt.usage) as AnthropicUsage | undefined;
      if (usage && typeof usage === 'object') {
        const hasIn = hasInputTokenFields(usage);
        const hasOut = typeof usage.output_tokens === 'number';
        if (hasIn || hasOut) {
          if (hasIn) {
            this.inputTokens = Math.max(this.inputTokens, sumInputTokens(usage));
          }
          if (hasOut) {
            this.outputTokens = Math.max(this.outputTokens, toNonNegativeInt(usage.output_tokens));
          }
          this.sawStartUsage = true;
        }
      }
      return;
    }

    if (evt.type === 'message_delta') {
      const usage = evt.usage as AnthropicUsage | undefined;
      if (usage && typeof usage === 'object') {
        const hasIn = hasInputTokenFields(usage);
        const hasOut = typeof usage.output_tokens === 'number';
        if (hasIn) {
          this.inputTokens = Math.max(this.inputTokens, sumInputTokens(usage));
        }
        if (hasOut) {
          this.outputTokens = Math.max(this.outputTokens, toNonNegativeInt(usage.output_tokens));
        }
        if (hasIn || hasOut) {
          this.sawDeltaUsage = true;
        }
      }
    }
  }

  resolveTotalTokens(reserved: number): number {
    const observed = this.inputTokens + this.outputTokens;
    if (this.sawDeltaUsage) {
      return observed;
    }
    if (this.sawStartUsage) {
      return Math.max(reserved, observed);
    }
    return reserved;
  }
}

export function wrapSseStreamWithReconciliation(
  upstreamBody: ReadableStream<Uint8Array>,
  reserved: number,
  onReconcile: (finalTokens: number) => Promise<void>,
): ReadableStream<Uint8Array> {
  const tracker = new SseUsageTracker();
  const decoder = new TextDecoder('utf-8');
  const reader = upstreamBody.getReader();
  let reconciled = false;

  const reconcileOnce = async (): Promise<void> => {
    if (reconciled) return;
    reconciled = true;
    tracker.feed(decoder.decode());
    tracker.finish();
    const finalTokens = tracker.resolveTotalTokens(reserved);
    await onReconcile(finalTokens);
  };

  return new ReadableStream<Uint8Array>({
    async pull(controller) {
      try {
        const { done, value } = await reader.read();
        if (done) {
          await reconcileOnce();
          controller.close();
          return;
        }
        if (value) {
          tracker.feed(decoder.decode(value, { stream: true }));
          controller.enqueue(value);
        }
      } catch (err) {
        await reconcileOnce();
        controller.error(err);
      }
    },
    async cancel(reason) {
      try {
        await reader.cancel(reason);
      } finally {
        await reconcileOnce();
      }
    },
  });
}
