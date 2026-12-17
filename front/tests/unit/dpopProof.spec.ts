// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

import { describe, expect, test, vi, beforeEach } from 'vitest';
import { buildDpopHtu, createDpopProofHeader, resolveSameOriginUrl } from '@/services/dpopProof';

const mockGetSSOClient = vi.fn();

vi.mock('@/ssoClientAccessor', () => ({
  getSSOClient: () => mockGetSSOClient(),
  setSSOClient: vi.fn(),
}));

describe('buildDpopHtu', () => {
  test('drops the query string because the server compares the path only', () => {
    expect(buildDpopHtu('https://api.onespend.app/api/sync/changes?last_sync=2026-12-11&limit=200')).toBe(
      'https://api.onespend.app/api/sync/changes',
    );
  });

  test('keeps the port of a local server', () => {
    expect(buildDpopHtu('http://localhost:8000/api/sync/full?since=3')).toBe('http://localhost:8000/api/sync/full');
  });
});

describe('resolveSameOriginUrl', () => {
  test('keeps an absolute URL of the API origin', () => {
    const resolved = resolveSameOriginUrl({
      url: 'https://api.onespend.app/api/budget-providers/1/image',
      base: 'https://api.onespend.app/api',
    });

    expect(resolved.isSameOrigin).toBe(true);
    expect(resolved.url).toBe('https://api.onespend.app/api/budget-providers/1/image');
  });

  test('resolves a root relative URL against the API base', () => {
    const resolved = resolveSameOriginUrl({
      url: '/api/budget-providers/1/image',
      base: 'https://api.onespend.app/api',
    });

    expect(resolved.isSameOrigin).toBe(true);
    expect(resolved.url).toBe('https://api.onespend.app/api/budget-providers/1/image');
  });

  test('resolves a relative URL against the path of the API base', () => {
    const resolved = resolveSameOriginUrl({
      url: 'budget-providers/1/image',
      base: 'https://api.onespend.app/api',
    });

    expect(resolved.isSameOrigin).toBe(true);
    expect(resolved.url).toBe('https://api.onespend.app/api/budget-providers/1/image');
  });

  test('refuses a URL of another origin', () => {
    const resolved = resolveSameOriginUrl({
      url: 'https://cdn.example.com/image.png',
      base: 'https://api.onespend.app/api',
    });

    expect(resolved.isSameOrigin).toBe(false);
  });

  test('refuses a URL when there is no base', () => {
    const resolved = resolveSameOriginUrl({ url: '/api/image', base: '' });

    expect(resolved.isSameOrigin).toBe(false);
    expect(resolved.url).toBe('/api/image');
  });
});

describe('createDpopProofHeader', () => {
  beforeEach(() => {
    mockGetSSOClient.mockReset();
    vi.spyOn(console, 'warn').mockImplementation(() => {});
  });

  test('signs with the method, the URI without query and the access token', async () => {
    const createDpopProof = vi.fn(async () => 'signed-proof');
    mockGetSSOClient.mockReturnValue({ dpopService: { createDpopProof } });

    const proof = await createDpopProofHeader({
      method: 'get',
      url: 'https://api.onespend.app/api/sync/changes?last_sync=1',
      accessToken: 'raw-token',
    });

    expect(proof).toBe('signed-proof');
    expect(createDpopProof).toHaveBeenCalledWith(
      'GET',
      'https://api.onespend.app/api/sync/changes',
      'raw-token',
    );
  });

  test('hashes the token without the Bearer scheme, like the SSO client does', async () => {
    const createDpopProof = vi.fn(async () => 'signed-proof');
    mockGetSSOClient.mockReturnValue({ dpopService: { createDpopProof } });

    await createDpopProofHeader({
      method: 'POST',
      url: 'https://api.onespend.app/api/sync/merge',
      accessToken: 'Bearer raw-token',
    });

    expect(createDpopProof).toHaveBeenCalledWith('POST', 'https://api.onespend.app/api/sync/merge', 'raw-token');
  });

  test('returns no proof when there is no access token', async () => {
    const createDpopProof = vi.fn(async () => 'signed-proof');
    mockGetSSOClient.mockReturnValue({ dpopService: { createDpopProof } });

    const proof = await createDpopProofHeader({
      method: 'GET',
      url: 'https://api.onespend.app/api/sync/full',
      accessToken: null,
    });

    expect(proof).toBeNull();
    expect(createDpopProof).not.toHaveBeenCalled();
  });

  test('fails soft when the SSO client is not initialized', async () => {
    mockGetSSOClient.mockImplementation(() => {
      throw new Error('SSOClient not initialized');
    });

    const proof = await createDpopProofHeader({
      method: 'GET',
      url: 'https://api.onespend.app/api/sync/full',
      accessToken: 'raw-token',
    });

    expect(proof).toBeNull();
  });

  test('retries the signing once when the signer fails transiently', async () => {
    const createDpopProof = vi.fn()
      .mockRejectedValueOnce(new Error('DPoP key pair not initialized'))
      .mockResolvedValueOnce('signed-proof');
    mockGetSSOClient.mockReturnValue({ dpopService: { createDpopProof } });

    const proof = await createDpopProofHeader({
      method: 'GET',
      url: 'https://api.onespend.app/api/sync/full',
      accessToken: 'raw-token',
    });

    expect(proof).toBe('signed-proof');
    expect(createDpopProof).toHaveBeenCalledTimes(2);
  });

  test('fails soft when the signer keeps failing', async () => {
    const createDpopProof = vi.fn(async () => {
      throw new Error('DPoP key pair not initialized');
    });
    mockGetSSOClient.mockReturnValue({ dpopService: { createDpopProof } });

    const proof = await createDpopProofHeader({
      method: 'GET',
      url: 'https://api.onespend.app/api/sync/full',
      accessToken: 'raw-token',
    });

    expect(proof).toBeNull();
    expect(createDpopProof).toHaveBeenCalledTimes(2);
  });

  test('fails soft when the client has no DPoP key pair', async () => {
    mockGetSSOClient.mockReturnValue({ dpopService: { createDpopProof: vi.fn(async () => {
      throw new Error('DPoP key pair not initialized');
    }) } });

    const proof = await createDpopProofHeader({
      method: 'GET',
      url: 'https://api.onespend.app/api/sync/full',
      accessToken: 'raw-token',
    });

    expect(proof).toBeNull();
  });

  test('fails soft when the client exposes no signer at all', async () => {
    mockGetSSOClient.mockReturnValue({});

    const proof = await createDpopProofHeader({
      method: 'GET',
      url: 'https://api.onespend.app/api/sync/full',
      accessToken: 'raw-token',
    });

    expect(proof).toBeNull();
  });
});
