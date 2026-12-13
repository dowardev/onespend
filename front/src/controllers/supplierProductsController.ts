// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

import { supplierProductsDb } from '@/db/controllers/supplierProductsDb';
import { syncQueue } from '@/services/syncQueue';
import { generateSyncId } from '@/utils/generateSyncId';
import { mergeProductMetadata } from '@/utils/supplierProducts';
import type { SupplierProductIdentity } from '@/utils/supplierProducts';

// The identity of a product (sync id, server id, supplier id, status,
// version and the audit fields) belongs to the stored row: the screen only
// owns the editable fields. The type carries that identity so a caller that
// keeps the product identity cannot lose it in the type checker.
export type Product = SupplierProductIdentity & {
  id?: string | number;
  name: string;
  price: number;
  imageBase64?: string | null;
};

class SupplierProductsController {
  async addProduct(params: { supplierId: string | number; product: Omit<Product, 'id' | 'sync_id'> }) {
    const { supplierId, product } = params;
    const now = Date.now();
    const syncId = generateSyncId();
    const entry = {
      ...product,
      sync_id: syncId,
      supplierId,
      createdAt: now,
      updatedAt: now,
    };

    syncQueue.syncSupplierProduct({ product: entry, operation: 'create' });

    return await supplierProductsDb.add({ entry: entry as any });
  }

  async updateProduct(params: { product: Product }) {
    const { product } = params;

    // The stored row owns the metadata that the server and the audit own:
    // the caller sends the editable fields of the product and nothing else,
    // and the Dexie put replaces the whole row, so every field the caller
    // omits is wiped from the stored row (the same class of defect as the
    // accounts, #39).
    const stored = product.sync_id
      ? await supplierProductsDb.getBySyncId({ syncId: product.sync_id })
      : null;

    const merged = mergeProductMetadata({
      base: stored,
      next: product as Product & SupplierProductIdentity,
    });

    const row = {
      ...merged,
      createdAt: merged.createdAt ?? Date.now(),
      updatedAt: Date.now(),
    };

    // The push carries the merged row so the server receives the version it
    // already knows instead of a reset one.
    syncQueue.syncSupplierProduct({ product: row, operation: 'update' });
    return await supplierProductsDb.put({ entry: row as any });
  }

  async deleteProduct(params: { syncId: string }) {
    const { syncId } = params;
    syncQueue.syncSupplierProduct({ product: { sync_id: syncId } as any, operation: 'delete' });
    return await supplierProductsDb.delete({ syncId });
  }
}

const supplierProductsController = new SupplierProductsController();
export default supplierProductsController;
export { SupplierProductsController };
