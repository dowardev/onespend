// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

// The identity of a supplier product belongs to the stored row, not to the
// screen: the form replaces the edited product with a new object that only
// carries the name, the price and the image, so a merge that does not carry
// the identity forward wipes the sync id and the server metadata of that
// product.

import { describe, it, expect } from 'vitest';

import { mergeProductMetadata } from '@/utils/supplierProducts';

describe('mergeProductMetadata', () => {
  it('keeps the identity of the stored product when the caller omits it', () => {
    const merged = mergeProductMetadata({
      base: {
        sync_id: 'prod-1',
        serverId: 5,
        supplierId: 'sup-1',
        status: 'active',
        version: 3,
        createdAt: 1700000000000,
        syncedAt: 1700000000001,
      },
      next: { name: 'Tornillos de acero', price: 12 },
    });

    expect(merged.sync_id).toBe('prod-1');
    expect(merged.serverId).toBe(5);
    expect(merged.supplierId).toBe('sup-1');
    expect(merged.status).toBe('active');
    expect(merged.version).toBe(3);
    expect(merged.createdAt).toBe(1700000000000);
    expect(merged.syncedAt).toBe(1700000000001);
  });

  it('takes the editable fields from the caller', () => {
    const merged = mergeProductMetadata({
      base: { sync_id: 'prod-1', name: 'Tornillos', price: 10 },
      next: { name: 'Tornillos de acero', price: 12 },
    });

    expect(merged.name).toBe('Tornillos de acero');
    expect(merged.price).toBe(12);
  });

  it('lets the caller send its own server id', () => {
    const merged = mergeProductMetadata({
      base: { sync_id: 'prod-1', serverId: 5 },
      next: { sync_id: 'prod-1', serverId: 99 },
    });

    expect(merged.serverId).toBe(99);
  });

  it('keeps the fields of the stored product that the caller does not know', () => {
    const merged = mergeProductMetadata<{ name: string; price: number; imageUrl?: string }>({
      base: { sync_id: 'prod-1', imageUrl: 'https://cdn.test/tornillos.png' },
      next: { name: 'Tornillos', price: 10 },
    });

    expect(merged.imageUrl).toBe('https://cdn.test/tornillos.png');
  });

  it('returns the caller product untouched when there is no stored one', () => {
    const merged = mergeProductMetadata({
      base: null,
      next: { name: 'Tornillos', price: 10 },
    });

    expect(merged.name).toBe('Tornillos');
    expect(merged.price).toBe(10);
    expect(merged.serverId).toBeNull();
  });
});
