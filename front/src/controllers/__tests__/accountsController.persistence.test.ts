// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

// LBDS-275 style integration test for the account persistence: a REAL Dexie
// instance (fake-indexeddb) and the real controller, so a regression in the
// row that reaches the database shows up here instead of as a silent
// "the account was not saved" in the UI. The sync queue is stubbed: it is the
// outbound contract, not the storage.

import 'fake-indexeddb/auto';
import { describe, it, expect, vi, beforeEach } from 'vitest';
import { setActivePinia, createPinia } from 'pinia';

vi.mock('@/services/syncQueue', () => ({
  syncQueue: {
    syncAccount: vi.fn(),
  },
}));

vi.mock('@/services/dataMediator', async () => {
  const { ref } = await import('vue');

  return {
    dataMediator: {
      refs: { accounts: ref([]), entries: ref([]) },
      reload: vi.fn(),
    },
  };
});

import accountsController from '@/controllers/accountsController';
import { accountsDb } from '@/db/controllers/accountsDb';
import { db } from '@/db/OneSpendDB';
import { syncQueue } from '@/services/syncQueue';
import { dataMediator } from '@/services/dataMediator';
import type { AccountRow } from '@/db/types';

const accountsRef = dataMediator.refs.accounts as { value: AccountRow[] };

describe('accountsController · persistence of the accounts', () => {
  beforeEach(async () => {
    vi.clearAllMocks();
    setActivePinia(createPinia());
    await db.accounts.clear();
    // The other persistence spec writes movements in the same fake-indexeddb
    // database: cleaning both tables keeps the two files independent of the
    // order in which vitest runs them.
    await db.budgetEntries.clear();
    accountsRef.value = [];
  });

  it('writes the account into the database', async () => {
    const saved = await accountsController.addAccount({
      account: { name: 'Banco', initialBalance: 100 },
    });

    expect(saved.sync_id).toBeTruthy();

    const row = await accountsDb.getBySyncId({ syncId: saved.sync_id! });

    expect(row).not.toBeNull();
    expect(row!.name).toBe('Banco');
    expect(row!.initialBalance).toBe(100);
    expect(typeof row!.createdAt).toBe('number');
    expect(typeof row!.updatedAt).toBe('number');
  });

  it('stores the initial balance as a number', async () => {
    const saved = await accountsController.addAccount({
      account: { name: 'Banco', initialBalance: '100' as unknown as number },
    });

    const row = await accountsDb.getBySyncId({ syncId: saved.sync_id! });

    expect(row!.initialBalance).toBe(100);
  });

  it('queues the new account for the sync', async () => {
    const saved = await accountsController.addAccount({
      account: { name: 'Banco', initialBalance: 100 },
    });

    expect(syncQueue.syncAccount).toHaveBeenCalledTimes(1);
    expect(syncQueue.syncAccount).toHaveBeenCalledWith(
      expect.objectContaining({ operation: 'create' }),
    );
    expect(syncQueue.syncAccount).toHaveBeenCalledWith(
      expect.objectContaining({ account: expect.objectContaining({ sync_id: saved.sync_id }) }),
    );
  });

  it('keeps the sync id and the row when the account is updated', async () => {
    const saved = await accountsController.addAccount({
      account: { name: 'Banco', initialBalance: 100 },
    });

    const updatedAtBefore = Date.now();

    await accountsController.updateAccount({
      account: {
        id: saved.id,
        sync_id: saved.sync_id,
        name: 'Banco Ahorro',
        // A DIFFERENT balance and the original creation date: with the same
        // value as the stored one, the assertion could not tell "preserved"
        // from "overwritten with the same number".
        initialBalance: 250,
        createdAt: saved.createdAt,
        updatedAt: saved.updatedAt,
      },
    });

    const row = await accountsDb.getBySyncId({ syncId: saved.sync_id! });

    expect(row!.name).toBe('Banco Ahorro');
    expect(row!.initialBalance).toBe(250);
    expect(row!.createdAt).toBe(saved.createdAt);
    expect(row!.updatedAt).toBeGreaterThanOrEqual(updatedAtBefore);
    expect(await accountsDb.getAll()).toHaveLength(1);
  });

  it('keeps the original creation date when the update does not send one', async () => {
    const saved = await accountsController.addAccount({
      account: { name: 'Banco', initialBalance: 100 },
    });

    // The real callers (the accounts page and the account cards) update an
    // account with the name and the balance only: the creation date is never
    // part of the payload. The stored date must survive that.
    await accountsController.updateAccount({
      account: {
        id: saved.id,
        sync_id: saved.sync_id,
        name: 'Banco Ahorro',
        initialBalance: 250,
      },
    });

    const row = await accountsDb.getBySyncId({ syncId: saved.sync_id! });

    expect(row!.createdAt).toBe(saved.createdAt);
    expect(syncQueue.syncAccount).toHaveBeenLastCalledWith(
      expect.objectContaining({
        operation: 'update',
        account: expect.objectContaining({ createdAt: saved.createdAt }),
      }),
    );
  });

  it('keeps the server metadata of the account when the update does not send it', async () => {
    // A row that already came from the server: it carries the server id and
    // the version the client needs to map the movements of the account and to
    // detect a divergence.
    await accountsDb.put({
      entry: {
        sync_id: 'acc-server-1',
        serverId: 42,
        name: 'Banco',
        initialBalance: 100,
        version: 3,
        createdAt: 1700000000000,
        updatedAt: 1700000000000,
        syncedAt: 1700000000000,
      },
    });

    await accountsController.updateAccount({
      account: {
        id: 'acc-server-1',
        sync_id: 'acc-server-1',
        name: 'Banco Ahorro',
        initialBalance: 250,
      },
    });

    const row = await accountsDb.getBySyncId({ syncId: 'acc-server-1' });

    expect(row!.name).toBe('Banco Ahorro');
    expect(row!.initialBalance).toBe(250);
    expect(row!.serverId).toBe(42);
    expect(row!.version).toBe(3);
    expect(row!.createdAt).toBe(1700000000000);
  });

  it('queues the update for the sync', async () => {
    const saved = await accountsController.addAccount({
      account: { name: 'Banco', initialBalance: 100 },
    });

    await accountsController.updateAccount({
      account: {
        id: saved.id,
        sync_id: saved.sync_id,
        name: 'Banco Ahorro',
        initialBalance: 100,
      },
    });

    expect(syncQueue.syncAccount).toHaveBeenLastCalledWith(
      expect.objectContaining({ operation: 'update' }),
    );
  });

  it('refuses to update an account without id', async () => {
    await expect(
      accountsController.updateAccount({ account: { name: 'Banco', initialBalance: 0 } }),
    ).rejects.toThrow('Account must have id to be updated');
  });

  it('removes the account from the database and queues the deletion', async () => {
    const saved = await accountsController.addAccount({
      account: { name: 'Banco', initialBalance: 100 },
    });

    accountsRef.value = [
      {
        sync_id: saved.sync_id!,
        name: 'Banco',
        initialBalance: 100,
        createdAt: Date.now(),
        updatedAt: Date.now(),
      },
    ];

    await accountsController.deleteAccount({ id: saved.sync_id! });

    expect(await accountsDb.getBySyncId({ syncId: saved.sync_id! })).toBeFalsy();
    expect(syncQueue.syncAccount).toHaveBeenLastCalledWith(
      expect.objectContaining({ operation: 'delete' }),
    );
  });

  it('ignores the deletion of an account that does not exist', async () => {
    await accountsController.deleteAccount({ id: 'unknown' });

    expect(syncQueue.syncAccount).not.toHaveBeenCalled();
  });
});
