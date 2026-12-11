// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

// Integration test of the "apply new balance" feature with a REAL Dexie
// database and the REAL controller: applying a target balance must leave a
// persisted movement attributed to the account, and that movement must move
// the computed balance to the target. The sync queue is stubbed: it is the
// outbound contract, not the storage.

import 'fake-indexeddb/auto';
import { describe, it, expect, vi, beforeEach } from 'vitest';
import { setActivePinia, createPinia } from 'pinia';

const { syncEntryMock, syncAccountMock } = vi.hoisted(() => ({
  syncEntryMock: vi.fn(),
  syncAccountMock: vi.fn(),
}));

vi.mock('@/services/syncQueue', () => ({
  syncQueue: {
    syncEntry: syncEntryMock,
    syncAccount: syncAccountMock,
  },
}));

import { useAccountBalance } from '@/composables/useAccountBalance';
import { db } from '@/db/OneSpendDB';
import { computeAccountsBalances } from '@/utils/accountBalance';

const ACCOUNT_ID = 'acc-1';

async function seedAccount() {
  await db.accounts.put({
    sync_id: ACCOUNT_ID,
    name: 'Banco',
    initialBalance: 1000,
  });
}

// The balance is computed from the PERSISTED account, not from a constant:
// a hardcoded opening balance would hide a row that was never stored.
async function balanceOf(rows: Array<Record<string, unknown>>) {
  const account = await db.accounts.get(ACCOUNT_ID);

  const balances = computeAccountsBalances({
    accounts: [{ id: ACCOUNT_ID, initialBalance: account?.initialBalance }],
    entries: rows as never,
  });

  return balances.get(ACCOUNT_ID);
}

describe('useAccountBalance · applying a new balance against the real storage', () => {
  beforeEach(async () => {
    vi.clearAllMocks();
    setActivePinia(createPinia());
    await db.budgetEntries.clear();
    await db.accounts.clear();
    await seedAccount();
  });

  it('persists an income when the target balance is above the current one', async () => {
    const { applyTargetBalance } = useAccountBalance();

    const applied = await applyTargetBalance({
      accountId: ACCOUNT_ID,
      targetBalance: 1500,
      currentBalance: 1000,
    });

    expect(applied).toBe(true);

    const rows = await db.budgetEntries.toArray();

    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({
      entryType: 'ingreso',
      amount: 500,
      accountId: ACCOUNT_ID,
    });
    expect(await db.accounts.count()).toBe(1);
  });

  it('persists an expense when the target balance is below the current one', async () => {
    const { applyTargetBalance } = useAccountBalance();

    const applied = await applyTargetBalance({
      accountId: ACCOUNT_ID,
      targetBalance: 400,
      currentBalance: 1000,
    });

    expect(applied).toBe(true);

    const rows = await db.budgetEntries.toArray();

    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({
      entryType: 'egreso',
      amount: 600,
      accountId: ACCOUNT_ID,
    });
    expect(await db.accounts.count()).toBe(1);
  });

  it('leaves the balance of the account at the target', async () => {
    const { applyTargetBalance } = useAccountBalance();

    await applyTargetBalance({
      accountId: ACCOUNT_ID,
      targetBalance: 1500,
      currentBalance: 1000,
    });

    const rows = await db.budgetEntries.toArray();

    expect(await balanceOf(rows as never)).toBe(1500);
  });

  it('persists nothing when the target balance already matches the current one', async () => {
    const { applyTargetBalance } = useAccountBalance();

    const applied = await applyTargetBalance({
      accountId: ACCOUNT_ID,
      targetBalance: 1000,
      currentBalance: 1000,
    });

    expect(applied).toBe(false);
    expect(await db.budgetEntries.count()).toBe(0);
  });

  it('leaves the account and its initial balance untouched', async () => {
    const { applyTargetBalance } = useAccountBalance();

    await applyTargetBalance({
      accountId: ACCOUNT_ID,
      targetBalance: 1500,
      currentBalance: 1000,
    });

    const stored = await db.accounts.get(ACCOUNT_ID);

    expect(stored?.initialBalance).toBe(1000);
    expect(await db.accounts.count()).toBe(1);
    expect(syncAccountMock).not.toHaveBeenCalled();
    expect(syncEntryMock).toHaveBeenCalledTimes(1);
  });
});
