// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

import { createDpopProofHeader, resolveSameOriginUrl } from '@/services/dpopProof';

/**
 * Fetches the image of a product.
 *
 * The image can be served by our own API (a root relative path, or an
 * absolute URL of the API) or by something else entirely (a CDN, the site of
 * the supplier). Only the first case is ours: the DPoP proof is signed over
 * an URI of our own origin and is useless anywhere else, and the bearer
 * token of the user is a credential that must never reach a third party.
 */
export async function fetchProductImageBlob(params: {
  imageUrl: string;
  apiBaseUrl: string;
  accessToken: string | null;
}): Promise<Blob | null> {
  const { imageUrl, apiBaseUrl, accessToken } = params;
  const resolved = resolveSameOriginUrl({ url: imageUrl, base: apiBaseUrl });
  const headers: Record<string, string> = {};

  if (resolved.isSameOrigin && accessToken) {
    headers['Authorization'] = `Bearer ${accessToken}`;
    const dpopProof = await createDpopProofHeader({
      method: 'GET',
      url: resolved.url,
      accessToken,
    });
    if (dpopProof) headers['DPoP'] = dpopProof;
  }

  const response = await fetch(resolved.url, { headers });
  if (!response.ok) return null;
  return await response.blob();
}
