// server/hosted-llm/test/routes/activate.test.ts
import { describe, it, expect, beforeEach, afterEach, beforeAll, afterAll } from 'vitest';
import { setupServer } from 'msw/node';
import { http, HttpResponse } from 'msw';
import worker from '../../src/index';
import { makeTestDb } from '../fixtures/test-db';
import {
  findAccountByBearerHash,
  findAccountByStripeCustomer,
  tryReserveTokens,
  updateStatus,
} from '../../src/db/accounts';
import { hashBearer } from '../../src/auth';

const server = setupServer();

beforeAll(() => server.listen({ onUnhandledRequest: 'bypass' }));
afterAll(() => server.close());
beforeEach(() => {});
afterEach(() => server.resetHandlers());

const env = (db: D1Database) => ({
  DB: db,
  STRIPE_SECRET_KEY: 'sk_test',
  STRIPE_WEBHOOK_SECRET: '',
  ANTHROPIC_API_KEY: '',
  ANTHROPIC_BASE_URL: '',
  UPSTREAM_MODE: 'anthropic' as const,
});

describe('POST /v1/activate', () => {
  it('creates account from valid Stripe session, returns bearer', async () => {
    server.use(
      http.get('https://api.stripe.com/v1/checkout/sessions/cs_test_valid', () =>
        HttpResponse.json({
          id: 'cs_test_valid',
          customer: 'cus_new',
          subscription: 'sub_new',
          status: 'complete',
        }),
      ),
    );

    const db = await makeTestDb();
    const req = new Request('https://w/v1/activate', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ session_id: 'cs_test_valid' }),
    });
    const res = await worker.fetch(req, env(db));
    expect(res.status).toBe(200);
    const body = (await res.json()) as { bearer: string; tier: string };
    expect(body.bearer).toMatch(/^sl_live_[A-Za-z0-9_-]{40}$/);
    expect(body.tier).toBe('pro');
  });

  it('rejects incomplete session with 400', async () => {
    server.use(
      http.get('https://api.stripe.com/v1/checkout/sessions/cs_incomplete', () =>
        HttpResponse.json({ id: 'cs_incomplete', status: 'open' }),
      ),
    );
    const db = await makeTestDb();
    const req = new Request('https://w/v1/activate', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ session_id: 'cs_incomplete' }),
    });
    expect((await worker.fetch(req, env(db))).status).toBe(400);
  });

  it('first activation succeeds; replay of same session returns 409 session_already_consumed', async () => {
    server.use(
      http.get('https://api.stripe.com/v1/checkout/sessions/cs_replay', () =>
        HttpResponse.json({
          id: 'cs_replay',
          customer: 'cus_replay',
          subscription: 'sub_replay',
          status: 'complete',
        }),
      ),
    );

    const db = await makeTestDb();
    const mkReq = () =>
      new Request('https://w/v1/activate', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ session_id: 'cs_replay' }),
      });

    const first = await worker.fetch(mkReq(), env(db));
    expect(first.status).toBe(200);
    const firstBody = (await first.json()) as { bearer: string };
    const originalBearer = firstBody.bearer;

    const second = await worker.fetch(mkReq(), env(db));
    expect(second.status).toBe(409);
    const secondBody = (await second.json()) as { error: string };
    expect(secondBody.error).toBe('session_already_consumed');

    // The original bearer must still be valid; replay must NOT have rotated it.
    const accountReq = new Request('https://w/v1/account', {
      headers: { Authorization: `Bearer ${originalBearer}` },
    });
    const accountRes = await worker.fetch(accountReq, env(db));
    expect(accountRes.status).toBe(200);
  });

  it('re-subscribing a returning Stripe customer updates account cleanly instead of crashing', async () => {
    server.use(
      http.get('https://api.stripe.com/v1/checkout/sessions/cs_first', () =>
        HttpResponse.json({
          id: 'cs_first',
          customer: 'cus_returning_e2e',
          subscription: 'sub_initial',
          status: 'complete',
        }),
      ),
      http.get('https://api.stripe.com/v1/checkout/sessions/cs_resub', () =>
        HttpResponse.json({
          id: 'cs_resub',
          customer: 'cus_returning_e2e',
          subscription: 'sub_resubscribed',
          status: 'complete',
        }),
      ),
    );

    const db = await makeTestDb();
    const activate = (sessionId: string) =>
      worker.fetch(
        new Request('https://w/v1/activate', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ session_id: sessionId }),
        }),
        env(db),
      );

    // 1. Initial subscription activation.
    const firstRes = await activate('cs_first');
    expect(firstRes.status).toBe(200);
    const firstBody = (await firstRes.json()) as { bearer: string; month_reset_at: number };

    // 2. Spend quota and cancel the original subscription.
    const initialAcc = await findAccountByBearerHash(db, await hashBearer(firstBody.bearer));
    expect(initialAcc).not.toBeNull();
    await tryReserveTokens(db, initialAcc!.idHash, 32000);
    await updateStatus(db, 'sub_initial', 'canceled');

    const canceledCheck = await worker.fetch(
      new Request('https://w/v1/account', {
        headers: { Authorization: `Bearer ${firstBody.bearer}` },
      }),
      env(db),
    );
    expect(canceledCheck.status).toBe(403);

    // 3. Re-subscribe with same customer_id and a brand-new subscription_id.
    const resubRes = await activate('cs_resub');
    expect(resubRes.status).toBe(200);
    const resubBody = (await resubRes.json()) as {
      bearer: string;
      tier: string;
      tokens_month_cap: number;
      month_reset_at: number;
    };
    expect(resubBody.bearer).toMatch(/^sl_live_[A-Za-z0-9_-]{40}$/);
    expect(resubBody.bearer).not.toBe(firstBody.bearer);
    expect(resubBody.month_reset_at).toBeGreaterThanOrEqual(firstBody.month_reset_at);

    // Old bearer is invalidated; new bearer is active with reset usage and new sub id.
    const oldBearerRes = await worker.fetch(
      new Request('https://w/v1/account', {
        headers: { Authorization: `Bearer ${firstBody.bearer}` },
      }),
      env(db),
    );
    expect(oldBearerRes.status).toBe(401);

    const newBearerRes = await worker.fetch(
      new Request('https://w/v1/account', {
        headers: { Authorization: `Bearer ${resubBody.bearer}` },
      }),
      env(db),
    );
    expect(newBearerRes.status).toBe(200);
    const accJson = (await newBearerRes.json()) as {
      status: string;
      tokens_used_month: number;
      tokens_month_cap: number;
    };
    expect(accJson.status).toBe('active');
    expect(accJson.tokens_used_month).toBe(0);
    expect(accJson.tokens_month_cap).toBe(50000);

    const stored = await findAccountByStripeCustomer(db, 'cus_returning_e2e');
    expect(stored?.stripeSubscriptionId).toBe('sub_resubscribed');

    // 4. Replaying the re-subscription session must still return 409 without rotating bearer.
    const replayRes = await activate('cs_resub');
    expect(replayRes.status).toBe(409);
    const afterReplayCheck = await worker.fetch(
      new Request('https://w/v1/account', {
        headers: { Authorization: `Bearer ${resubBody.bearer}` },
      }),
      env(db),
    );
    expect(afterReplayCheck.status).toBe(200);
  });

  it('concurrent activations of the same session: exactly one wins and one returns 409', async () => {
    server.use(
      http.get('https://api.stripe.com/v1/checkout/sessions/cs_concurrent', () =>
        HttpResponse.json({
          id: 'cs_concurrent',
          customer: 'cus_concurrent',
          subscription: 'sub_concurrent',
          status: 'complete',
        }),
      ),
    );

    const db = await makeTestDb();
    const mkReq = () =>
      new Request('https://w/v1/activate', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ session_id: 'cs_concurrent' }),
      });

    const [r1, r2] = await Promise.all([worker.fetch(mkReq(), env(db)), worker.fetch(mkReq(), env(db))]);
    const statuses = [r1.status, r2.status].sort();
    expect(statuses).toEqual([200, 409]);

    const winner = r1.status === 200 ? r1 : r2;
    const winnerBody = (await winner.json()) as { bearer: string };
    const check = await worker.fetch(
      new Request('https://w/v1/account', {
        headers: { Authorization: `Bearer ${winnerBody.bearer}` },
      }),
      env(db),
    );
    expect(check.status).toBe(200);
  });
});
