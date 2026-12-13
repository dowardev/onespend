// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

// The identity of a supplier product belongs to the stored row, not to the
// screen. The form replaces the edited product with a new object that only
// carries the name, the price and the image, so a write that does not carry
// the identity forward wipes the sync id and the server metadata of that
// product: the sync queue can no longer link the stored row to the server
// one, and the local copy drifts from the server copy.

export type SupplierProductIdentity = {
  sync_id?: string;
  serverId?: number | null;
  supplierId?: string;
  status?: string;
  version?: number;
  createdAt?: number;
  syncedAt?: number;
};

/**
 * Merges the caller product with the stored product it refers to.
 *
 * The caller owns the editable fields (name, price, image); the stored
 * product owns the identity (sync id, server id, supplier id, status,
 * version) and the audit fields. The identity of the caller wins when it
 * sends one, so an explicit server id is never overwritten.
 */
export function mergeProductMetadata<T extends object>(params: {
  base?: object | null;
  next: T;
}): T & SupplierProductIdentity {
  const base = (params.base ?? {}) as SupplierProductIdentity;
  const next = params.next as SupplierProductIdentity;

  const merged = { ...params.base, ...params.next } as Record<string, unknown>;

  const identity: SupplierProductIdentity = {
    sync_id: next.sync_id ?? base.sync_id,
    serverId: next.serverId ?? base.serverId ?? null,
    supplierId: next.supplierId ?? base.supplierId,
    status: next.status ?? base.status,
    version: next.version ?? base.version,
    createdAt: next.createdAt ?? base.createdAt,
    syncedAt: next.syncedAt ?? base.syncedAt,
  };

  Object.keys(identity).forEach((key) => {
    const value = identity[key as keyof SupplierProductIdentity];

    if (value === undefined) {
      delete merged[key];

      return;
    }

    merged[key] = value;
  });

  return merged as T & SupplierProductIdentity;
}
