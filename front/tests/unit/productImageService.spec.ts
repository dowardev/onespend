// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

// GitHub #47 follow-up: the product image was fetched with the bearer token
// of the user even when the image was served by another origin. The DPoP
// proof was withheld in that case (it is useless outside our origin), but
// the token was not: the session of the user was handed to a third party.

import { describe, expect, test, vi, beforeEach } from 'vitest';
import { fetchProductImageBlob } from '@/services/productImageService';

const mockCreateDpopProof = vi.fn();

vi.mock('@/ssoClientAccessor', () => ({
  getSSOClient: () => ({
    dpopService: {
      createDpopProof: (...args: unknown[]) => mockCreateDpopProof(...args),
    },
  }),
  setSSOClient: vi.fn(),
}));

const fetchMock = vi.fn();

function headersOfCall(callIndex = 0): Record<string, string> {
  const call = fetchMock.mock.calls[callIndex];
  return (call?.[1]?.headers ?? {}) as Record<string, string>;
}

describe('fetchProductImageBlob', () => {
  beforeEach(() => {
    fetchMock.mockReset();
    fetchMock.mockResolvedValue({
      ok: true,
      blob: async () => new Blob(['image-bytes']),
    });
    vi.stubGlobal('fetch', fetchMock);
    mockCreateDpopProof.mockReset();
    mockCreateDpopProof.mockResolvedValue('dpop-proof');
  });

  test('sends the token and the proof to an image of our own API', async () => {
    const blob = await fetchProductImageBlob({
      imageUrl: 'https://api.onespend.app/api/budget-providers/1/image',
      apiBaseUrl: 'https://api.onespend.app/api',
      accessToken: 'user-token',
    });

    expect(blob).not.toBeNull();
    expect(fetchMock).toHaveBeenCalledTimes(1);
    expect(fetchMock.mock.calls[0]?.[0]).toBe('https://api.onespend.app/api/budget-providers/1/image');
    expect(headersOfCall()).toEqual({
      Authorization: 'Bearer user-token',
      DPoP: 'dpop-proof',
    });
  });

  test('resolves a root relative URL against the API base and signs it', async () => {
    await fetchProductImageBlob({
      imageUrl: '/api/budget-providers/1/image',
      apiBaseUrl: 'https://api.onespend.app/api',
      accessToken: 'user-token',
    });

    expect(fetchMock.mock.calls[0]?.[0]).toBe('https://api.onespend.app/api/budget-providers/1/image');
    expect(headersOfCall()).toEqual({
      Authorization: 'Bearer user-token',
      DPoP: 'dpop-proof',
    });
  });

  test('never sends the token of the user to another origin', async () => {
    await fetchProductImageBlob({
      imageUrl: 'https://cdn.example.com/image.png',
      apiBaseUrl: 'https://api.onespend.app/api',
      accessToken: 'user-token',
    });

    expect(fetchMock.mock.calls[0]?.[0]).toBe('https://cdn.example.com/image.png');
    expect(headersOfCall()).toEqual({});
    expect(mockCreateDpopProof).not.toHaveBeenCalled();
  });

  test('sends no Authorization header when there is no session token', async () => {
    await fetchProductImageBlob({
      imageUrl: 'https://api.onespend.app/api/budget-providers/1/image',
      apiBaseUrl: 'https://api.onespend.app/api',
      accessToken: null,
    });

    expect(headersOfCall()).toEqual({});
  });

  test('returns no blob when the request is not answered', async () => {
    fetchMock.mockResolvedValue({ ok: false, blob: async () => new Blob([]) });

    const blob = await fetchProductImageBlob({
      imageUrl: 'https://api.onespend.app/api/budget-providers/1/image',
      apiBaseUrl: 'https://api.onespend.app/api',
      accessToken: 'user-token',
    });

    expect(blob).toBeNull();
  });
});

describe('fetchProductImageBlob origin bypass vectors', () => {
  beforeEach(() => {
    fetchMock.mockReset();
    fetchMock.mockResolvedValue({
      ok: true,
      blob: async () => new Blob(['image-bytes']),
    });
    vi.stubGlobal('fetch', fetchMock);
    mockCreateDpopProof.mockReset();
    mockCreateDpopProof.mockResolvedValue('dpop-proof');
  });

  const cases: Array<{ name: string; imageUrl: string }> = [
    { name: 'a protocol relative URL of another origin', imageUrl: '//cdn.example.com/image.png' },
    { name: 'a URL with our origin in the userinfo part', imageUrl: 'https://api.onespend.app@evil.example.com/image.png' },
    { name: 'a sibling subdomain', imageUrl: 'https://cdn.api.onespend.app/image.png' },
    { name: 'another port of our own host', imageUrl: 'https://api.onespend.app:8443/image.png' },
  ];

  for (const { name, imageUrl } of cases) {
    test(`sends neither the token nor the proof to ${name}`, async () => {
      await fetchProductImageBlob({
        imageUrl,
        apiBaseUrl: 'https://api.onespend.app/api',
        accessToken: 'user-token',
      });

      expect(headersOfCall()).toEqual({});
      expect(mockCreateDpopProof).not.toHaveBeenCalled();
    });
  }

  test('sends neither the token nor the proof when the API base is unknown', async () => {
    await fetchProductImageBlob({
      imageUrl: 'https://api.onespend.app/api/budget-providers/1/image',
      apiBaseUrl: '',
      accessToken: 'user-token',
    });

    expect(headersOfCall()).toEqual({});
    expect(mockCreateDpopProof).not.toHaveBeenCalled();
  });

  test('signs the proof over the resolved URL without its query', async () => {
    await fetchProductImageBlob({
      imageUrl: '/api/budget-providers/1/image?v=2',
      apiBaseUrl: 'https://api.onespend.app/api',
      accessToken: 'user-token',
    });

    expect(mockCreateDpopProof).toHaveBeenCalledWith(
      'GET',
      'https://api.onespend.app/api/budget-providers/1/image',
      'user-token',
    );
  });
});
