// server/hosted-llm/src/routes/analyze.ts
import { requireAuth, json } from '../auth';
import { tryReserveTokens, adjustTokens } from '../db/accounts';
import { forwardMessages, extractTokenCount, estimateInputTokens, type AnthropicUsage } from '../upstream';
import type { Env } from '../types';

const ANALYZE_MAX_TOKENS = 500;

const ANALYZE_PROMPT = `You are identifying a household inventory item from a photo. Respond with JSON matching this schema:
{"item_name": string, "brand"?: string, "model"?: string, "description": string, "category": string, "estimated_price"?: number, "confidence": number}
No prose, no markdown, just the JSON object.`;

export async function handleAnalyze(req: Request, env: Env): Promise<Response> {
  const auth = await requireAuth(env.DB, req);
  if ('response' in auth) return auth.response;

  let body: { image?: string; existing_label?: string; context_frame?: string };
  try {
    const parsed = await req.json();
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return json(400, { error: 'bad_json' });
    }
    body = parsed as { image?: string; existing_label?: string; context_frame?: string };
  } catch {
    return json(400, { error: 'bad_json' });
  }
  if (typeof body.image !== 'string' || !body.image) return json(400, { error: 'missing_image' });

  const content: Array<Record<string, unknown>> = [
    { type: 'image', source: { type: 'base64', media_type: 'image/jpeg', data: body.image } },
    {
      type: 'text',
      text: body.existing_label ? `Existing label: ${body.existing_label}` : 'Identify this item.',
    },
  ];

  const upstreamBody: Record<string, unknown> = {
    model: 'claude-sonnet-4-6',
    max_tokens: ANALYZE_MAX_TOKENS,
    system: ANALYZE_PROMPT,
    messages: [{ role: 'user', content }],
  };

  const reserved = estimateInputTokens(upstreamBody) + ANALYZE_MAX_TOKENS;
  // Atomic reservation guards against concurrent analyze calls squeaking under
  // the cap and against image prompts bypassing remaining quota.
  const claimed = await tryReserveTokens(env.DB, auth.account.idHash, reserved);
  if (!claimed) {
    return json(429, { error: 'quota_exceeded' });
  }

  let upstreamResp: Response;
  try {
    upstreamResp = await forwardMessages(upstreamBody, env);
  } catch (err) {
    await adjustTokens(env.DB, auth.account.idHash, -reserved);
    throw err;
  }

  if (!upstreamResp.ok) {
    // Refund the reservation because the failed upstream call did not consume quota.
    await adjustTokens(env.DB, auth.account.idHash, -reserved);
    const errText = await upstreamResp.text();
    return new Response(errText, {
      status: upstreamResp.status,
      headers: { 'Content-Type': upstreamResp.headers.get('Content-Type') ?? 'application/json' },
    });
  }

  const payload = (await upstreamResp.json()) as {
    content?: Array<{ type: string; text?: string }>;
    usage?: AnthropicUsage;
  };

  const text = payload.content?.find((c) => c.type === 'text')?.text ?? '{}';
  let parsed: Record<string, unknown>;
  try {
    parsed = JSON.parse(text);
  } catch {
    parsed = { item_name: 'Unknown', description: text, category: 'Other', confidence: 0.3 };
  }

  // Reconcile reservation with actual upstream usage when reported.
  if (payload.usage) {
    const actual = extractTokenCount(payload);
    await adjustTokens(env.DB, auth.account.idHash, actual - reserved);
  }

  return json(200, parsed);
}
