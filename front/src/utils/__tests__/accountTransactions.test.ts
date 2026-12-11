// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

// Unit coverage for the movements of an account: which entries belong to the
// account and in which order the modal lists them.
//
// The attribution must be the same one the balance uses (`buildAccountTotals`
// in `utils/accountBalance.ts`): an entry belongs to the account it points to
// and to every account of its groups. If the list missed the grouped entries,
// the running balance shown next to it would not add up to the account's
// balance.

import { describe, expect, it } from 'vitest';
import { accountBalanceFromTransactions, accountTransactions } from '../accountTransactions';

const ENTRIES = [
  {
    id: 1,
    date: '2026-01-10',
    entryType: 'ingreso',
    amount: 1000,
    accountId: 'acc-1',
    createdAt: 10,
    name: 'Salario',
  },
  {
    id: 2,
    date: '2026-01-11',
    entryType: 'egreso',
    amount: 200,
    accountId: 'acc-1',
    groups: [{ accountId: 'acc-2' }],
    createdAt: 20,
    name: 'Compra',
  },
  {
    id: 3,
    date: '2026-01-12',
    entryType: 'egreso',
    amount: 50,
    accountId: 'acc-3',
    createdAt: 30,
    name: 'Ajena',
  },
  {
    id: 4,
    date: '2026-01-12',
    entryType: 'ingreso',
    amount: 70,
    accountId: null,
    groups: [{ accountId: 'acc-1' }],
    createdAt: 40,
    name: 'Grupal',
  },
];

function idsOf(accountId: string | number | null) {
  return accountTransactions({ entries: ENTRIES, accountId }).map((tx) => tx.id);
}

describe('accountTransactions · attribution', () => {
  it('attributes the entries of the account', () => {
    expect(idsOf('acc-1')).toContain(1);
  });

  it('attributes the entries that reach the account through one of their groups', () => {
    expect(idsOf('acc-1')).toContain(2);
    expect(idsOf('acc-2')).toContain(2);
  });

  it('attributes the entries of a group even when they point to no account', () => {
    expect(idsOf('acc-1')).toContain(4);
  });

  it('excludes the entries of another account', () => {
    expect(idsOf('acc-1')).not.toContain(3);
    expect(idsOf('acc-3')).toEqual([3]);
  });

  it('excludes the entries whose group points to no account', () => {
    const entries = [
      { id: 9, date: '2026-01-10', accountId: null, groups: [{ accountId: null }] },
    ];

    expect(accountTransactions({ entries, accountId: 'acc-1' })).toEqual([]);
  });

  it('returns nothing when there is no account', () => {
    expect(accountTransactions({ entries: ENTRIES, accountId: null })).toEqual([]);
    expect(accountTransactions({ entries: ENTRIES, accountId: undefined })).toEqual([]);
  });
});

describe('accountTransactions · order', () => {
  it('lists the movements from the newest to the oldest', () => {
    expect(idsOf('acc-1')).toEqual([4, 2, 1]);
  });

  it('breaks a tie on the same date with the newest creation first', () => {
    const entries = [
      { id: 1, date: '2026-01-10', createdAt: 10, accountId: 'acc-1' },
      { id: 2, date: '2026-01-10', createdAt: 20, accountId: 'acc-1' },
    ];

    expect(accountTransactions({ entries, accountId: 'acc-1' }).map((tx) => tx.id)).toEqual([2, 1]);
  });

  it('breaks a tie on the same date and creation with the newest numeric id first', () => {
    const entries = [
      { id: 1, date: '2026-01-10', createdAt: 10, accountId: 'acc-1' },
      { id: 2, date: '2026-01-10', createdAt: 10, accountId: 'acc-1' },
    ];

    expect(accountTransactions({ entries, accountId: 'acc-1' }).map((tx) => tx.id)).toEqual([2, 1]);
  });

  it('keeps the input order when the ids are the UUIDs of the production rows', () => {
    // In production the id of a movement is the UUID of its `sync_id`
    // (`mapEntryRow` in `stores/budgetEntriesStore.ts`), and the tie-break of
    // the util is numeric (`Number(b.id) || 0`): it cannot order two UUIDs,
    // so the sort is stable and the input order wins. This test pins that
    // effective behaviour instead of a numeric order that never happens.
    const entries = [
      {
        id: '6f1c2a54-0000-4000-8000-000000000001',
        date: '2026-01-10',
        createdAt: 10,
        accountId: 'acc-1',
      },
      {
        id: '6f1c2a54-0000-4000-8000-000000000002',
        date: '2026-01-10',
        createdAt: 10,
        accountId: 'acc-1',
      },
    ];

    expect(accountTransactions({ entries, accountId: 'acc-1' }).map((tx) => tx.id)).toEqual([
      '6f1c2a54-0000-4000-8000-000000000001',
      '6f1c2a54-0000-4000-8000-000000000002',
    ]);
  });
});

describe('accountTransactions · rows', () => {
  it('maps the entries to the rows the modal renders', () => {
    const entries = [
      {
        id: 1,
        date: '2026-01-10',
        entryType: 'ingreso',
        amount: 1000,
        accountId: 'acc-1',
        createdAt: 10,
        name: 'Salario',
      },
      { id: 2, date: '2026-01-11', accountId: 'acc-1' },
    ];

    expect(accountTransactions({ entries, accountId: 'acc-1' })).toEqual([
      { id: 2, date: '2026-01-11', type: 'egreso', amount: 0, createdAt: 0, name: '-' },
      { id: 1, date: '2026-01-10', type: 'ingreso', amount: 1000, createdAt: 10, name: 'Salario' },
    ]);
  });
});

describe('accountBalanceFromTransactions · balance', () => {
  const transactions = accountTransactions({ entries: ENTRIES, accountId: 'acc-1' });

  it('adds the incomes and subtracts the expenses over the initial balance', () => {
    expect(accountBalanceFromTransactions({ initialBalance: 500, transactions })).toBe(1370);
  });

  it('treats a missing initial balance as zero', () => {
    expect(accountBalanceFromTransactions({ transactions })).toBe(870);
    expect(accountBalanceFromTransactions({ initialBalance: null, transactions })).toBe(870);
  });
});
