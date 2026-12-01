// server/hosted-llm/test/db/accounts.test.ts
import { describe, it, expect, beforeEach } from 'vitest';
import {
  activateAccountWithSession,
  adjustTokens,
  createAccount,
  findAccountByBearerHash,
  findAccountByStripeCustomer,
  findAccountByStripeSubscription,
  incrementTokens,
  resetQuota,
  tryReserveTokens,
  updateStatus,
} from '../../src/db/accounts';
import { makeTestDb } from '../fixtures/test-db';

describe('accounts DAO', () => {
  let db: D1Database;

  beforeEach(async () => {
    db = await makeTestDb();
  });

  it('creates and retrieves account by bearer hash', async () => {
    const now = Date.now();
    await createAccount(db, {
      stripeCustomerId: 'cus_test1',
      stripeSubscriptionId: 'sub_test1',
      bearerHash: 'hash1',
      tokensMonthCap: 50000,
      monthResetAt: now + 30 * 86400 * 1000,
    });

    const found = await findAccountByBearerHash(db, 'hash1');
    expect(found?.stripeCustomerId).toBe('cus_test1');
    expect(found?.tokensUsedMonth).toBe(0);
  });

  it('incrementTokens returns true when under cap, false when over', async () => {
    const account = await createAccount(db, {
      stripeCustomerId: 'cus_test2',
      stripeSubscriptionId: 'sub_test2',
      bearerHash: 'hash2',
      tokensMonthCap: 100,
      monthResetAt: Date.now() + 30 * 86400 * 1000,
    });

    expect(await incrementTokens(db, account.idHash, 50)).toBe(true);
    expect(await incrementTokens(db, account.idHash, 60)).toBe(false); // 50+60 > 100
  });

  it('tryReserveTokens and incrementTokens reject zero, negative, float, and NaN amounts', async () => {
    const account = await createAccount(db, {
      stripeCustomerId: 'cus_neg',
      stripeSubscriptionId: 'sub_neg',
      bearerHash: 'hash_neg',
      tokensMonthCap: 100,
      monthResetAt: Date.now() + 30 * 86400 * 1000,
    });
    expect(await tryReserveTokens(db, account.idHash, 40)).toBe(true);

    for (const bad of [0, -1, -40, 1.5, Number.NaN, Number.POSITIVE_INFINITY]) {
      expect(await tryReserveTokens(db, account.idHash, bad)).toBe(false);
      expect(await incrementTokens(db, account.idHash, bad)).toBe(false);
    }

    const after = await findAccountByBearerHash(db, 'hash_neg');
    expect(after?.tokensUsedMonth).toBe(40);
  });

  it('adjustTokens enforces cap when requested, records overages on reconciliation, and floors at 0', async () => {
    const account = await createAccount(db, {
      stripeCustomerId: 'cus_adj',
      stripeSubscriptionId: 'sub_adj',
      bearerHash: 'hash_adj',
      tokensMonthCap: 100,
      monthResetAt: Date.now() + 30 * 86400 * 1000,
    });
    expect(await tryReserveTokens(db, account.idHash, 60)).toBe(true);

    // Enforced cap rejects top-up that would exceed cap.
    const blocked = await adjustTokens(db, account.idHash, 50, { enforceCap: true });
    expect(blocked.applied).toBe(false);
    expect(blocked.capExceeded).toBe(true);
    expect(blocked.tokensUsedMonth).toBe(60);

    // Non-integer deltas throw RangeError.
    await expect(adjustTokens(db, account.idHash, 1.25)).rejects.toThrow(RangeError);
    await expect(adjustTokens(db, account.idHash, Number.NaN)).rejects.toThrow(RangeError);

    // Negative refunds floor at 0.
    const floored = await adjustTokens(db, account.idHash, -200);
    expect(floored.tokensUsedMonth).toBe(0);
    expect(floored.capExceeded).toBe(false);

    // Post-call reconciliation records actual overage and flags capExceeded.
    expect(await tryReserveTokens(db, account.idHash, 80)).toBe(true);
    const over = await adjustTokens(db, account.idHash, 50);
    expect(over.applied).toBe(true);
    expect(over.tokensUsedMonth).toBe(130);
    expect(over.capExceeded).toBe(true);
    expect(await tryReserveTokens(db, account.idHash, 1)).toBe(false);
  });

  it('activateAccountWithSession upserts returning customer atomically and resets monthly usage', async () => {
    const oldReset = Date.now() + 1000;
    const first = await activateAccountWithSession(db, {
      sessionId: 'cs_dao_1',
      stripeCustomerId: 'cus_returning',
      stripeSubscriptionId: 'sub_old',
      bearerHash: 'hash_old',
      tokensMonthCap: 50000,
      monthResetAt: oldReset,
    });
    expect(first.status).toBe('activated');
    if (first.status !== 'activated') throw new Error('expected activated');

    await tryReserveTokens(db, first.account.idHash, 12345);
    await updateStatus(db, 'sub_old', 'canceled');

    const newReset = Date.now() + 30 * 86400 * 1000;
    const resub = await activateAccountWithSession(db, {
      sessionId: 'cs_dao_2',
      stripeCustomerId: 'cus_returning',
      stripeSubscriptionId: 'sub_new',
      bearerHash: 'hash_new',
      tokensMonthCap: 50000,
      monthResetAt: newReset,
    });
    expect(resub.status).toBe('activated');
    if (resub.status !== 'activated') throw new Error('expected activated');

    expect(resub.account.idHash).toBe(first.account.idHash);
    expect(resub.account.stripeSubscriptionId).toBe('sub_new');
    expect(resub.account.status).toBe('active');
    expect(resub.account.bearerHash).toBe('hash_new');
    expect(resub.account.tokensUsedMonth).toBe(0);
    expect(resub.account.monthResetAt).toBe(newReset);
    expect(await findAccountByBearerHash(db, 'hash_old')).toBeNull();
    expect(await findAccountByStripeSubscription(db, 'sub_old')).toBeNull();
    expect((await findAccountByStripeCustomer(db, 'cus_returning'))?.stripeSubscriptionId).toBe('sub_new');
  });

  it('activateAccountWithSession rolls back consumed_sessions if account upsert fails', async () => {
    await createAccount(db, {
      stripeCustomerId: 'cus_owner',
      stripeSubscriptionId: 'sub_taken',
      bearerHash: 'hash_owner',
      tokensMonthCap: 50000,
      monthResetAt: Date.now() + 30 * 86400 * 1000,
    });

    // Different customer colliding on UNIQUE stripe_subscription_id fails statement 2.
    await expect(
      activateAccountWithSession(db, {
        sessionId: 'cs_should_not_burn',
        stripeCustomerId: 'cus_other',
        stripeSubscriptionId: 'sub_taken',
        bearerHash: 'hash_other',
        tokensMonthCap: 50000,
        monthResetAt: Date.now() + 30 * 86400 * 1000,
      }),
    ).rejects.toThrow();

    // The checkout session must NOT have been burned in consumed_sessions.
    const row = await db
      .prepare('SELECT session_id FROM consumed_sessions WHERE session_id = ?')
      .bind('cs_should_not_burn')
      .first();
    expect(row).toBeNull();
  });

  it('resetQuota zeroes used and bumps month_reset_at', async () => {
    const now = Date.now();
    const account = await createAccount(db, {
      stripeCustomerId: 'cus_test3',
      stripeSubscriptionId: 'sub_test3',
      bearerHash: 'hash3',
      tokensMonthCap: 100,
      monthResetAt: now,
    });
    await incrementTokens(db, account.idHash, 75);
    await resetQuota(db, account.idHash);
    const after = await findAccountByBearerHash(db, 'hash3');
    expect(after?.tokensUsedMonth).toBe(0);
    expect(after?.monthResetAt).toBeGreaterThan(now);
  });
});
