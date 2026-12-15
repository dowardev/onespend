// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

import { describe, expect, test, vi, beforeEach } from 'vitest';
import { listAttachments, deleteAttachments } from '@/services/attachmentService';
import { setSSOClient } from '@/ssoClientAccessor';
import type { SSOClient } from '@dowardev/sso-client';

vi.mock('@/services/tokenStorage', () => ({
  getToken: vi.fn(async () => 'raw-token'),
}));

vi.mock('@/services/sync/syncConfig', () => ({
  resolveApiBaseUrl: vi.fn(async () => 'https://api.onespend.app'),
  readSyncConfig: vi.fn(async () => ({ enabled: true, hasServerUrl: true })),
}));

function installSsoClient(createDpopProof: ReturnType<typeof vi.fn>): void {
  setSSOClient({ dpopService: { createDpopProof } } as unknown as SSOClient);
}

describe('attachmentService DPoP proof', () => {
  const fetchMock = vi.fn(async () => ({
    ok: true,
    status: 200,
    json: async () => ({ data: [], total: 0 }),
  }));

  beforeEach(() => {
    fetchMock.mockClear();
    vi.stubGlobal('fetch', fetchMock);
  });

  test('signs the listing request', async () => {
    const createDpopProof = vi.fn(async () => 'signed-proof');
    installSsoClient(createDpopProof);

    await listAttachments('entry-1');

    expect(createDpopProof).toHaveBeenCalledWith(
      'GET',
      'https://api.onespend.app/api/budget-entries/entry-1/attachments',
      'raw-token',
    );
    const [url, init] = fetchMock.mock.calls[0] as [string, { headers: Record<string, string> }];
    expect(url).toBe('https://api.onespend.app/api/budget-entries/entry-1/attachments');
    expect(init.headers.DPoP).toBe('signed-proof');
    expect(init.headers.Authorization).toBe('Bearer raw-token');
  });

  test('signs the batch delete request with its own method', async () => {
    const createDpopProof = vi.fn(async () => 'signed-proof');
    installSsoClient(createDpopProof);

    await deleteAttachments([7, 8]);

    expect(createDpopProof).toHaveBeenCalledWith(
      'POST',
      'https://api.onespend.app/api/attachments/batch-delete',
      'raw-token',
    );
    const [, init] = fetchMock.mock.calls[0] as [string, { headers: Record<string, string> }];
    expect(init.headers.DPoP).toBe('signed-proof');
  });
});
