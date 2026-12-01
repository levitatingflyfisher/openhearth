// server/hosted-llm/src/routes/messages.ts
import { requireAuth, json } from '../auth';
import { tryReserveTokens, adjustTokens } from '../db/accounts';
import {
  forwardMessages,
  extractTokenCount,
  resolveAllowedModel,
  validateMaxTokens,
  estimateInputTokens,
  wrapSseStreamWithReconciliation,
  type AnthropicUsage,
} from '../upstream';
import type { Env } from '../types';

export async function handleMessages(req: Request, env: Env): Promise<Response> {
  const auth = await requireAuth(env.DB, req);
  if ('response' in auth) return auth.response;

  let body: Record<string, unknown>;
  try {
    const parsed = await req.json();
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return json(400, { error: 'bad_json' });
    }
    body = parsed as Record<string, unknown>;
  } catch {
    return json(400, { error: 'bad_json' });
  }

  const resolvedModel = resolveAllowedModel(body.model);
  if (!resolvedModel) {
    return json(400, { error: 'invalid_model' });
  }

  const maxTokens = validateMaxTokens(body.max_tokens);
  if (maxTokens === null) {
    return json(400, { error: 'invalid_max_tokens' });
  }

  // Reserve estimated input tokens plus requested max output tokens in one
  // atomic UPDATE before calling upstream so concurrent requests or huge
  // prompts with tiny max_tokens cannot bypass the monthly cap.
  const estimatedInputTokens = estimateInputTokens(body);
  const reserved = estimatedInputTokens + maxTokens;
  const claimed = await tryReserveTokens(env.DB, auth.account.idHash, reserved);
  if (!claimed) {
    return json(429, { error: 'quota_exceeded' });
  }

  const forwardBody: Record<string, unknown> = {
    ...body,
    model: resolvedModel,
    max_tokens: maxTokens,
  };
  const isStreaming = body.stream === true;

  let upstreamResp: Response;
  try {
    upstreamResp = await forwardMessages(forwardBody, env);
  } catch (err) {
    // Network failure before receiving a status: refund the reservation.
    await adjustTokens(env.DB, auth.account.idHash, -reserved);
    throw err;
  }

  if (isStreaming) {
    // Non-2xx from upstream arrives as JSON (or error text), not SSE.
    if (!upstreamResp.ok) {
      await adjustTokens(env.DB, auth.account.idHash, -reserved);
      const errText = await upstreamResp.text();
      return new Response(errText, {
        status: upstreamResp.status,
        headers: { 'Content-Type': upstreamResp.headers.get('Content-Type') ?? 'application/json' },
      });
    }

    if (!upstreamResp.body) {
      return new Response(null, {
        status: upstreamResp.status,
        headers: {
          'Content-Type': 'text/event-stream',
          'Cache-Control': 'no-cache',
        },
      });
    }

    const reconciledStream = wrapSseStreamWithReconciliation(
      upstreamResp.body,
      reserved,
      async (finalTokens) => {
        await adjustTokens(env.DB, auth.account.idHash, finalTokens - reserved);
      },
    );

    return new Response(reconciledStream, {
      status: upstreamResp.status,
      headers: {
        'Content-Type': 'text/event-stream',
        'Cache-Control': 'no-cache',
      },
    });
  }

  if (!upstreamResp.ok) {
    // Roll back the full reservation because a failed upstream call costs nothing.
    await adjustTokens(env.DB, auth.account.idHash, -reserved);
    const errText = await upstreamResp.text();
    return new Response(errText, {
      status: upstreamResp.status,
      headers: { 'Content-Type': upstreamResp.headers.get('Content-Type') ?? 'application/json' },
    });
  }

  const payload = (await upstreamResp.json()) as { usage?: AnthropicUsage };

  if (payload.usage) {
    // Reconcile the reservation with actual usage (negative delta releases
    // unused quota; positive delta records any overage immediately).
    const actual = extractTokenCount(payload);
    await adjustTokens(env.DB, auth.account.idHash, actual - reserved);
  }

  return new Response(JSON.stringify(payload), {
    status: upstreamResp.status,
    headers: { 'Content-Type': 'application/json' },
  });
}
