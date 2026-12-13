// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

// Integration test for the supplier persistence: a REAL Dexie instance
// (fake-indexeddb) and the real controllers, so a regression in the row that
// reaches the database shows up here instead of as a silent "the supplier was
// not saved" in the UI. The sync queue is stubbed: it is the outbound
// contract, not the storage.
//
// The screen sends the name and the products of a supplier and nothing else,
// so the stored row has to own the metadata that the server and the audit
// own. A Dexie put replaces the whole row: a field the caller omits is wiped
// from the stored row (the same class of defect as the accounts, #39).

import 'fake-indexeddb/auto';
import { describe, it, expect, vi, beforeEach } from 'vitest';
import { setActivePinia, createPinia } from 'pinia';

vi.mock('@/services/syncQueue', () => ({
  syncQueue: {
    syncProvider: vi.fn(),
    syncSupplierProduct: vi.fn(),
  },
}));

vi.mock('@/services/syncService', () => ({
  syncService: {
    queueOperation: vi.fn(),
    getQueueCount: vi.fn(() => 0),
  },
}));

import suppliersController from '@/controllers/suppliersController';
import supplierProductsController from '@/controllers/supplierProductsController';
import { suppliersDb } from '@/db/controllers/suppliersDb';
import { supplierProductsDb } from '@/db/controllers/supplierProductsDb';
import { db } from '@/db/OneSpendDB';
import { syncQueue } from '@/services/syncQueue';
import type { SupplierRow, SupplierProductRow } from '@/db/types';

const SEED_SYNC_ID = 'sup-1';
const SEED_CREATED_AT = 1700000000000;
const SEED_SYNCED_AT = 1700000000001;

async function seedSupplier(params: { overrides?: Partial<SupplierRow> } = {}): Promise<SupplierRow> {
  const row: SupplierRow = {
    sync_id: SEED_SYNC_ID,
    serverId: 42,
    name: 'Ferretería',
    version: 7,
    status: 'active',
    createdAt: SEED_CREATED_AT,
    updatedAt: SEED_CREATED_AT,
    syncedAt: SEED_SYNCED_AT,
    ...params.overrides,
  };

  await suppliersDb.put({ entry: row });

  return row;
}

describe('suppliersController · persistence of the suppliers', () => {
  beforeEach(async () => {
    vi.clearAllMocks();
    setActivePinia(createPinia());
    await db.suppliers.clear();
    await db.supplierProducts.clear();
  });

  it('keeps the creation date when the supplier is updated', async () => {
    await seedSupplier();

    await suppliersController.updateSupplier({
      s: { id: SEED_SYNC_ID, sync_id: SEED_SYNC_ID, name: 'Ferretería del barrio' },
    });

    const row = await suppliersDb.getBySyncId({ syncId: SEED_SYNC_ID });

    expect(row!.createdAt).toBe(SEED_CREATED_AT);
  });

  it('keeps the server metadata when the supplier is updated', async () => {
    await seedSupplier();

    await suppliersController.updateSupplier({
      s: { id: SEED_SYNC_ID, sync_id: SEED_SYNC_ID, name: 'Ferretería del barrio' },
    });

    const row = await suppliersDb.getBySyncId({ syncId: SEED_SYNC_ID });

    expect(row!.serverId).toBe(42);
    expect(row!.version).toBe(7);
    expect(row!.status).toBe('active');
    expect(row!.syncedAt).toBe(SEED_SYNCED_AT);
  });

  it('lets the caller send its own server id', async () => {
    await seedSupplier();

    await suppliersController.updateSupplier({
      s: { id: SEED_SYNC_ID, sync_id: SEED_SYNC_ID, name: 'Ferretería', serverId: 99 },
    });

    const row = await suppliersDb.getBySyncId({ syncId: SEED_SYNC_ID });

    expect(row!.serverId).toBe(99);
  });

  it('takes the name from the caller', async () => {
    await seedSupplier();

    await suppliersController.updateSupplier({
      s: { id: SEED_SYNC_ID, sync_id: SEED_SYNC_ID, name: 'Ferretería del barrio' },
    });

    const row = await suppliersDb.getBySyncId({ syncId: SEED_SYNC_ID });

    expect(row!.name).toBe('Ferretería del barrio');
  });

  it('keeps the identity of a product the caller updates', async () => {
    await seedSupplier({
      overrides: {
        products: [
          {
            sync_id: 'prod-1',
            serverId: 5,
            supplierId: SEED_SYNC_ID,
            name: 'Tornillos',
            price: 10,
            status: 'active',
          },
        ],
      },
    });

    await suppliersController.updateSupplier({
      s: {
        id: SEED_SYNC_ID,
        sync_id: SEED_SYNC_ID,
        name: 'Ferretería',
        products: [{ sync_id: 'prod-1', name: 'Tornillos de acero', price: 12 } as never],
      },
    });

    const row = await suppliersDb.getBySyncId({ syncId: SEED_SYNC_ID });
    const product = row!.products![0];

    expect(product.name).toBe('Tornillos de acero');
    expect(product.price).toBe(12);
    expect(product.serverId).toBe(5);
    expect(product.supplierId).toBe(SEED_SYNC_ID);
    expect(product.status).toBe('active');
  });

  it('removes the products that the user deleted', async () => {
    await seedSupplier({
      overrides: {
        products: [
          { sync_id: 'prod-1', serverId: 5, supplierId: SEED_SYNC_ID, name: 'Tornillos', price: 10 },
          { sync_id: 'prod-2', serverId: 6, supplierId: SEED_SYNC_ID, name: 'Alicate', price: 20 },
        ],
      },
    });

    // The screen sends only the products that survived the edit.
    await suppliersController.updateSupplier({
      s: {
        id: SEED_SYNC_ID,
        sync_id: SEED_SYNC_ID,
        name: 'Ferretería',
        products: [{ sync_id: 'prod-1', name: 'Tornillos', price: 10 } as never],
      },
    });

    const row = await suppliersDb.getBySyncId({ syncId: SEED_SYNC_ID });

    expect(row!.products).toHaveLength(1);
    expect(row!.products![0].sync_id).toBe('prod-1');
  });

  it('pushes the version that the server already knows', async () => {
    await seedSupplier();

    await suppliersController.updateSupplier({
      s: { id: SEED_SYNC_ID, sync_id: SEED_SYNC_ID, name: 'Ferretería del barrio' },
    });

    const call = (
      syncQueue.syncProvider as unknown as { mock: { calls: unknown[][] } }
    ).mock.calls[0][0] as {
      provider: { version?: number };
      operation: string;
    };

    expect(call.operation).toBe('update');
    expect(call.provider.version).toBe(7);
  });
});

describe('supplierProductsController · persistence of the products', () => {
  beforeEach(async () => {
    vi.clearAllMocks();
    setActivePinia(createPinia());
    await db.suppliers.clear();
    await db.supplierProducts.clear();
  });

  it('keeps the server metadata when the product is updated', async () => {
    const row: SupplierProductRow = {
      sync_id: 'prod-1',
      serverId: 5,
      supplierId: SEED_SYNC_ID,
      name: 'Tornillos',
      price: 10,
      version: 3,
      status: 'active',
      createdAt: SEED_CREATED_AT,
      updatedAt: SEED_CREATED_AT,
      syncedAt: SEED_SYNCED_AT,
    };

    await supplierProductsDb.put({ entry: row });

    await supplierProductsController.updateProduct({
      product: { sync_id: 'prod-1', name: 'Tornillos de acero', price: 12 },
    });

    const stored = await supplierProductsDb.getBySyncId({ syncId: 'prod-1' });

    expect(stored!.name).toBe('Tornillos de acero');
    expect(stored!.price).toBe(12);
    expect(stored!.serverId).toBe(5);
    expect(stored!.version).toBe(3);
    expect(stored!.status).toBe('active');
    expect(stored!.createdAt).toBe(SEED_CREATED_AT);
    expect(stored!.syncedAt).toBe(SEED_SYNCED_AT);
  });
});
