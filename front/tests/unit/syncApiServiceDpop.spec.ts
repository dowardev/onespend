// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

import { describe, expect, test, vi, beforeEach } from 'vitest';
import { SyncApiService } from '@/services/sync/SyncApiService';
import { setSSOClient } from '@/ssoClientAccessor';
import type { SSOClient } from '@dowardev/sso-client';

const mockFetchWithTimeout = vi.fn();

vi.mock('@/utils/fetchWithTimeout', () => ({
  fetchWithTimeout: (...args: unknown[]) => mockFetchWithTimeout(...args),
}));

vi.mock('@/services/tokenStorage', () => ({
  getToken: vi.fn(async () => 'raw-token'),
}));

vi.mock('@/services/sync/syncConfig', () => ({
  resolveApiBaseUrl: vi.fn(async () => 'https://api.onespend.app'),
}));

vi.mock('@/services/sync/deviceId', () => ({
  getDeviceId: vi.fn(async () => 'device-1'),
}));

function installSsoClient(createDpopProof: ReturnType<typeof vi.fn>): void {
  setSSOClient({ dpopService: { createDpopProof } } as unknown as SSOClient);
}

describe('SyncApiService DPoP proof', () => {
  beforeEach(() => {
    mockFetchWithTimeout.mockReset();
    mockFetchWithTimeout.mockResolvedValue({
      ok: true,
      status: 200,
      json: async () => ({}),
    });
  });

  test('signs the request that carries a query string without the query in the URI', async () => {
    const createDpopProof = vi.fn(async () => 'signed-proof');
    installSsoClient(createDpopProof);

    await new SyncApiService().getChanges({ lastSync: '2026-12-11' });

    expect(createDpopProof).toHaveBeenCalledWith(
      'GET',
      'https://api.onespend.app/api/sync/changes',
      'raw-token',
    );
    const [params] = mockFetchWithTimeout.mock.calls[0] as [{ options: { headers: Record<string, string> } }];
    expect(params.options.headers.DPoP).toBe('signed-proof');
    expect(params.options.headers.Authorization).toBe('Bearer raw-token');
  });

  test('signs a POST with its own method', async () => {
    const createDpopProof = vi.fn(async () => 'signed-proof');
    installSsoClient(createDpopProof);

    await new SyncApiService().merge({ data: [] });

    expect(createDpopProof).toHaveBeenCalledWith(
      'POST',
      'https://api.onespend.app/api/sync/merge',
      'raw-token',
    );
    const [params] = mockFetchWithTimeout.mock.calls[0] as [{ options: { headers: Record<string, string> } }];
    expect(params.options.headers.DPoP).toBe('signed-proof');
  });

  test('keeps the request working when no proof can be signed', async () => {
    const createDpopProof = vi.fn(async () => {
      throw new Error('DPoP key pair not initialized');
    });
    installSsoClient(createDpopProof);
    vi.spyOn(console, 'warn').mockImplementation(() => {});

    await new SyncApiService().merge({ data: [] });

    const [params] = mockFetchWithTimeout.mock.calls[0] as [{ options: { headers: Record<string, string> } }];
    expect(params.options.headers.DPoP).toBeUndefined();
    expect(params.options.headers.Authorization).toBe('Bearer raw-token');
  });
});
