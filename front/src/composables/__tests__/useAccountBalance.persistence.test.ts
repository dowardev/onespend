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

const ACCOUNT = { id: 'acc-1', initialBalance: 1000 };

// This spec loads the real Dexie database, the real controllers and the real
// Pinia stores. The suite runs the files in parallel, so the default 5s
// timeout is too tight when the machine is busy.
vi.setConfig({ testTimeout: 20000 });

function balanceOf(rows: Array<Record<string, unknown>>) {
  const balances = computeAccountsBalances({
    accounts: [ACCOUNT],
    entries: rows as never,
  });

  return balances.get(String(ACCOUNT.id));
}

describe('useAccountBalance · applying a new balance against the real storage', () => {
  beforeEach(async () => {
    vi.clearAllMocks();
    setActivePinia(createPinia());
    await db.budgetEntries.clear();
    await db.accounts.clear();
  });

  it('persists an income when the target balance is above the current one', async () => {
    const { applyTargetBalance } = useAccountBalance();

    const applied = await applyTargetBalance({
      accountId: 'acc-1',
      targetBalance: 1500,
      currentBalance: 1000,
    });

    expect(applied).toBe(true);

    const rows = await db.budgetEntries.toArray();

    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({
      entryType: 'ingreso',
      amount: 500,
      accountId: 'acc-1',
    });
  });

  it('persists an expense when the target balance is below the current one', async () => {
    const { applyTargetBalance } = useAccountBalance();

    const applied = await applyTargetBalance({
      accountId: 'acc-1',
      targetBalance: 400,
      currentBalance: 1000,
    });

    expect(applied).toBe(true);

    const rows = await db.budgetEntries.toArray();

    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({
      entryType: 'egreso',
      amount: 600,
      accountId: 'acc-1',
    });
  });

  it('leaves the balance of the account at the target', async () => {
    const { applyTargetBalance } = useAccountBalance();

    await applyTargetBalance({
      accountId: 'acc-1',
      targetBalance: 1500,
      currentBalance: 1000,
    });

    const rows = await db.budgetEntries.toArray();

    expect(balanceOf(rows as never)).toBe(1500);
  });

  it('persists nothing when the target balance already matches the current one', async () => {
    const { applyTargetBalance } = useAccountBalance();

    const applied = await applyTargetBalance({
      accountId: 'acc-1',
      targetBalance: 1000,
      currentBalance: 1000,
    });

    expect(applied).toBe(false);
    expect(await db.budgetEntries.count()).toBe(0);
  });

  it('leaves the account and its initial balance untouched', async () => {
    await db.accounts.put({ sync_id: 'acc-1', name: 'Banco', initialBalance: 1000 });

    const { applyTargetBalance } = useAccountBalance();

    await applyTargetBalance({
      accountId: 'acc-1',
      targetBalance: 1500,
      currentBalance: 1000,
    });

    const stored = await db.accounts.get('acc-1');

    expect(stored?.initialBalance).toBe(1000);
    expect(syncAccountMock).not.toHaveBeenCalled();
    expect(syncEntryMock).toHaveBeenCalledTimes(1);
  });
});
