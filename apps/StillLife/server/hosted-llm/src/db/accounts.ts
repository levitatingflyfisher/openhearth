// server/hosted-llm/src/db/accounts.ts
import type { Account } from '../types';

interface CreateAccountInput {
  stripeCustomerId: string;
  stripeSubscriptionId: string;
  bearerHash: string;
  tokensMonthCap: number;
  monthResetAt: number;
}

export interface ActivateAccountInput extends CreateAccountInput {
  sessionId: string;
}

export type ActivateAccountResult =
  | { status: 'activated'; account: Account }
  | { status: 'already_consumed' };

export interface AdjustTokensOptions {
  enforceCap?: boolean;
}

export interface AdjustTokensResult {
  applied: boolean;
  tokensUsedMonth: number;
  tokensMonthCap: number;
  capExceeded: boolean;
}

export async function createAccount(db: D1Database, input: CreateAccountInput): Promise<Account> {
  const now = Date.now();
  const idHash = await sha256Hex(input.stripeCustomerId);
  await db.prepare(
    `INSERT INTO accounts (id_hash, stripe_customer_id, stripe_subscription_id, tier, status, bearer_hash, tokens_used_month, tokens_month_cap, month_reset_at, created_at, updated_at)
     VALUES (?, ?, ?, 'pro', 'active', ?, 0, ?, ?, ?, ?)`,
  ).bind(idHash, input.stripeCustomerId, input.stripeSubscriptionId, input.bearerHash, input.tokensMonthCap, input.monthResetAt, now, now).run();
  const account = await findAccountByBearerHash(db, input.bearerHash);
  if (!account) throw new Error('insert-then-select returned no row');
  return account;
}

/**
 * Atomically consumes a Stripe Checkout session and upserts the customer's
 * account in a single D1 batch transaction.
 *
 * - Returning Stripe customers (same `stripe_customer_id` / `id_hash`, new
 *   `stripe_subscription_id`) update in place with `status = 'active'`, the
 *   new subscription id, rotated `bearer_hash`, refreshed `month_reset_at`,
 *   and reset monthly usage.
 * - Replaying an already-consumed `session_id` aborts the batch on the first
 *   statement so the existing account and bearer remain untouched.
 * - If the account upsert fails for any other reason, D1 rolls back the whole
 *   batch so the checkout session is never burned on error.
 */
export async function activateAccountWithSession(
  db: D1Database,
  input: ActivateAccountInput,
): Promise<ActivateAccountResult> {
  const now = Date.now();
  const idHash = await sha256Hex(input.stripeCustomerId);

  const claimStmt = db
    .prepare('INSERT INTO consumed_sessions (session_id, consumed_at) VALUES (?, ?)')
    .bind(input.sessionId, now);

  const upsertStmt = db
    .prepare(
      `INSERT INTO accounts (
         id_hash, stripe_customer_id, stripe_subscription_id, tier, status,
         bearer_hash, tokens_used_month, tokens_month_cap, month_reset_at,
         created_at, updated_at
       )
       VALUES (?, ?, ?, 'pro', 'active', ?, 0, ?, ?, ?, ?)
       ON CONFLICT(id_hash) DO UPDATE SET
         stripe_subscription_id = excluded.stripe_subscription_id,
         tier = excluded.tier,
         status = 'active',
         bearer_hash = excluded.bearer_hash,
         tokens_month_cap = excluded.tokens_month_cap,
         month_reset_at = excluded.month_reset_at,
         tokens_used_month = CASE
           WHEN accounts.stripe_subscription_id IS NOT excluded.stripe_subscription_id
             OR accounts.status != 'active'
             OR accounts.month_reset_at <= excluded.updated_at
           THEN 0
           ELSE accounts.tokens_used_month
         END,
         updated_at = excluded.updated_at`,
    )
    .bind(
      idHash,
      input.stripeCustomerId,
      input.stripeSubscriptionId,
      input.bearerHash,
      input.tokensMonthCap,
      input.monthResetAt,
      now,
      now,
    );

  try {
    await db.batch([claimStmt, upsertStmt]);
  } catch (err) {
    const consumed = await db
      .prepare('SELECT 1 AS present FROM consumed_sessions WHERE session_id = ?')
      .bind(input.sessionId)
      .first();
    if (consumed) {
      return { status: 'already_consumed' };
    }
    throw err;
  }

  const account = await findAccountByBearerHash(db, input.bearerHash);
  if (!account) throw new Error('upsert-then-select returned no row');
  return { status: 'activated', account };
}

export async function findAccountByBearerHash(db: D1Database, bearerHash: string): Promise<Account | null> {
  const row = await db.prepare('SELECT * FROM accounts WHERE bearer_hash = ?').bind(bearerHash).first();
  return row ? rowToAccount(row) : null;
}

export async function findAccountByStripeCustomer(db: D1Database, customerId: string): Promise<Account | null> {
  const idHash = await sha256Hex(customerId);
  const row = await db.prepare('SELECT * FROM accounts WHERE id_hash = ?').bind(idHash).first();
  return row ? rowToAccount(row) : null;
}

export async function findAccountByStripeSubscription(db: D1Database, subId: string): Promise<Account | null> {
  const row = await db.prepare('SELECT * FROM accounts WHERE stripe_subscription_id = ?').bind(subId).first();
  return row ? rowToAccount(row) : null;
}

export async function incrementTokens(db: D1Database, idHash: string, delta: number): Promise<boolean> {
  if (!Number.isInteger(delta) || delta <= 0) return false;
  const result = await db.prepare(
    `UPDATE accounts
     SET tokens_used_month = tokens_used_month + ?, updated_at = ?
     WHERE id_hash = ? AND ? > 0 AND tokens_used_month + ? <= tokens_month_cap`,
  ).bind(delta, Date.now(), idHash, delta, delta).run();
  return (result.meta.changes ?? 0) > 0;
}

/**
 * Atomically reserves `amount` tokens against the account's monthly quota.
 *
 * Returns true if the reservation succeeded. Returns false (without modifying
 * the row) if `amount` is not a positive integer or would push the running
 * total above the cap. Callers MUST follow a successful reservation with a
 * corresponding `adjustTokens` once upstream usage is known (positive delta to
 * top-up, negative to refund/rollback).
 */
export async function tryReserveTokens(db: D1Database, idHash: string, amount: number): Promise<boolean> {
  if (!Number.isInteger(amount) || amount <= 0) return false;
  const result = await db.prepare(
    `UPDATE accounts
     SET tokens_used_month = tokens_used_month + ?, updated_at = ?
     WHERE id_hash = ? AND ? > 0 AND tokens_used_month + ? <= tokens_month_cap`,
  ).bind(amount, Date.now(), idHash, amount, amount).run();
  return (result.meta.changes ?? 0) > 0;
}

/**
 * Applies a signed integer adjustment to the running token usage. Used to
 * reconcile a prior reservation with actual upstream usage (delta = actual -
 * reserved) or to roll back a reservation when the upstream call fails.
 *
 * - Negative deltas floor at 0 via MAX(0, ...).
 * - When `options.enforceCap` is true and `delta > 0`, the update is rejected
 *   atomically if `tokens_used_month + delta > tokens_month_cap`.
 * - For post-call reconciliation (`enforceCap` false/omitted), the full actual
 *   spend is always recorded so overages immediately reflect in `capExceeded`
 *   and block subsequent reservations.
 */
export async function adjustTokens(
  db: D1Database,
  idHash: string,
  delta: number,
  options: AdjustTokensOptions = {},
): Promise<AdjustTokensResult> {
  if (!Number.isInteger(delta)) {
    throw new RangeError('Token adjustment delta must be an integer');
  }

  let applied = true;
  if (delta !== 0) {
    if (options.enforceCap && delta > 0) {
      const result = await db.prepare(
        `UPDATE accounts
         SET tokens_used_month = tokens_used_month + ?, updated_at = ?
         WHERE id_hash = ? AND tokens_used_month + ? <= tokens_month_cap`,
      ).bind(delta, Date.now(), idHash, delta).run();
      applied = (result.meta.changes ?? 0) > 0;
    } else {
      await db.prepare(
        `UPDATE accounts
         SET tokens_used_month = MAX(0, tokens_used_month + ?), updated_at = ?
         WHERE id_hash = ?`,
      ).bind(delta, Date.now(), idHash).run();
    }
  }

  const row = await db
    .prepare('SELECT tokens_used_month, tokens_month_cap FROM accounts WHERE id_hash = ?')
    .bind(idHash)
    .first();
  const tokensUsedMonth = typeof row?.tokens_used_month === 'number' ? row.tokens_used_month : 0;
  const tokensMonthCap = typeof row?.tokens_month_cap === 'number' ? row.tokens_month_cap : 0;

  return {
    applied,
    tokensUsedMonth,
    tokensMonthCap,
    capExceeded: !applied || (tokensMonthCap > 0 && tokensUsedMonth >= tokensMonthCap),
  };
}

export async function resetQuota(db: D1Database, idHash: string): Promise<void> {
  const now = Date.now();
  const nextReset = now + 30 * 86400 * 1000;
  await db.prepare(
    'UPDATE accounts SET tokens_used_month = 0, month_reset_at = ?, updated_at = ? WHERE id_hash = ?',
  ).bind(nextReset, now, idHash).run();
}

export async function rotateBearer(db: D1Database, idHash: string, newBearerHash: string): Promise<void> {
  await db.prepare(
    'UPDATE accounts SET bearer_hash = ?, updated_at = ? WHERE id_hash = ?',
  ).bind(newBearerHash, Date.now(), idHash).run();
}

export async function updateStatus(db: D1Database, subId: string, status: Account['status']): Promise<void> {
  await db.prepare(
    'UPDATE accounts SET status = ?, updated_at = ? WHERE stripe_subscription_id = ?',
  ).bind(status, Date.now(), subId).run();
}

export async function deleteAccount(db: D1Database, idHash: string): Promise<void> {
  await db.prepare('DELETE FROM accounts WHERE id_hash = ?').bind(idHash).run();
}

function rowToAccount(row: Record<string, unknown>): Account {
  return {
    idHash: row.id_hash as string,
    stripeCustomerId: row.stripe_customer_id as string,
    stripeSubscriptionId: row.stripe_subscription_id as string | null,
    tier: row.tier as 'pro',
    status: row.status as Account['status'],
    bearerHash: row.bearer_hash as string,
    tokensUsedMonth: row.tokens_used_month as number,
    tokensMonthCap: row.tokens_month_cap as number,
    monthResetAt: row.month_reset_at as number,
    createdAt: row.created_at as number,
    updatedAt: row.updated_at as number,
  };
}

async function sha256Hex(input: string): Promise<string> {
  const data = new TextEncoder().encode(input);
  const buf = await crypto.subtle.digest('SHA-256', data);
  return Array.from(new Uint8Array(buf)).map((b) => b.toString(16).padStart(2, '0')).join('');
}
