// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

import { getSSOClient } from '@/ssoClientAccessor';

/**
 * GitHub #47: the SSO binds every access token it issues through the SSO
 * client to the client's DPoP key (`cnf.jkt`), so the backend rejects any
 * request that carries the token without a proof signed with that key:
 *
 *   {"message":"DPoP proof requerido para este token","error":"sso_authentication_failed"}
 *
 * The proof travels in the `DPoP` header. This module is the single place
 * that knows how to produce it, so every authenticated request in the app
 * signs the same way.
 */

/**
 * The published `@dowardev/sso-client` does not export `DpopService` and
 * declares `SSOClient.dpopService` as private, so the signer is reached
 * through a narrow structural cast. The property exists at runtime
 * (`dist/index.js`: `this.dpopService = e`), which is the same approach
 * the fix merged in `dowardev/lifeline` (PR #29) uses.
 */
type DpopSigner = {
  createDpopProof(htm: string, htu: string, accessToken?: string): Promise<string>;
};

type SsoClientWithDpop = {
  dpopService?: DpopSigner;
};

/**
 * Builds the `htu` the server expects. The server compares the claim
 * strictly against `getSchemeAndHttpHost() . getBaseUrl() . getPathInfo()`
 * (`Dowardev\SsoServer\Middleware\SsoAuthMiddleware`), so the query string
 * must be left out — a proof signed with the full URL is rejected.
 */
export function buildDpopHtu(url: string): string {
  const parsed = new URL(url);
  return `${parsed.origin}${parsed.pathname}`;
}

/**
 * Signs a DPoP proof for one request, or returns `null` when there is no
 * proof to send. Signing fails soft on purpose: a missing SSO client, a
 * missing key pair or a broken signer must not break the request that was
 * already working before, so the call goes out without the header.
 */
export async function createDpopProofHeader(params: {
  method: string;
  url: string;
  accessToken: string | null;
}): Promise<string | null> {
  const { method, url, accessToken } = params;
  if (!accessToken) return null;

  // The SSO client strips the scheme before hashing the token for the
  // `ath` claim; the stored token may or may not carry it.
  const token = accessToken.replace(/^Bearer\s+/i, '');

  try {
    const client = getSSOClient() as unknown as SsoClientWithDpop;
    const signer = client.dpopService;
    if (!signer) return null;
    return await signer.createDpopProof(method.toUpperCase(), buildDpopHtu(url), token);
  } catch (error) {
    console.warn('[dpop] continuing without a DPoP proof:', error);
    return null;
  }
}
