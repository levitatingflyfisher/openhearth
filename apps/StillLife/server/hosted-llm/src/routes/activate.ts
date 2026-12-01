// server/hosted-llm/src/routes/activate.ts
import { json, generateBearer, hashBearer } from '../auth';
import { activateAccountWithSession } from '../db/accounts';
import { fetchCheckoutSession } from '../stripe';
import type { Env } from '../types';

const DEFAULT_TOKENS_MONTH_CAP = 50000;

export async function handleActivate(req: Request, env: Env): Promise<Response> {
  let body: { session_id?: unknown };
  try {
    const parsed = await req.json();
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return json(400, { error: 'bad_json' });
    }
    body = parsed as { session_id?: unknown };
  } catch {
    return json(400, { error: 'bad_json' });
  }
  if (typeof body.session_id !== 'string' || !body.session_id.trim()) {
    return json(400, { error: 'missing_session_id' });
  }
  const sessionId = body.session_id.trim();

  let session;
  try {
    session = await fetchCheckoutSession(sessionId, env);
  } catch {
    return json(400, { error: 'invalid_session' });
  }

  if (session.status !== 'complete' || !session.subscription || !session.customer) {
    return json(400, { error: 'session_incomplete' });
  }

  const bearer = generateBearer();
  const bearerHash = await hashBearer(bearer);
  const monthResetAt = Date.now() + 30 * 86400 * 1000;

  // Claim the checkout session and upsert the customer account in one D1 batch
  // transaction so returning Stripe customers update cleanly and any write
  // failure rolls back the session claim instead of burning it.
  const result = await activateAccountWithSession(env.DB, {
    sessionId,
    stripeCustomerId: session.customer,
    stripeSubscriptionId: session.subscription,
    bearerHash,
    tokensMonthCap: DEFAULT_TOKENS_MONTH_CAP,
    monthResetAt,
  });

  if (result.status === 'already_consumed') {
    return json(409, { error: 'session_already_consumed' });
  }

  return json(200, {
    bearer,
    tier: result.account.tier,
    tokens_month_cap: result.account.tokensMonthCap,
    month_reset_at: result.account.monthResetAt,
  });
}
