// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

import { getToken } from '../tokenStorage';
import { createDpopProofHeader } from '../dpopProof';
import { fetchWithTimeout } from '@/utils/fetchWithTimeout';
import { resolveApiBaseUrl } from './syncConfig';
import { getDeviceId } from './deviceId';

// LBDS-289: the API URL is no longer a build-time constant. Every method
// reads it through `resolveApiBaseUrl()` so the user's Settings choice
// (and the disabled flag) are honored at request time. The build-time
// env URL is only used as a placeholder in the Settings UI — when the
// URL is empty or sync is off, the service refuses to touch the network
// instead of silently falling back to the bundled server.

export class AuthExpiredError extends Error {
  constructor() {
    super('Authentication expired');
    this.name = 'AuthExpiredError';
  }
}

/**
 * LBDS-289: thrown by every SyncApiService method when the user has not
 * enabled sync in Settings (or has cleared the URL). Callers should
 * catch it and skip the HTTP work — the queue is intentionally drained
 * with no work done so the offline queue stays intact.
 */
export class SyncDisabledError extends Error {
  constructor() {
    super('Sync is disabled in Settings');
    this.name = 'SyncDisabledError';
  }
}

/**
 * LBDS-289: reads the current API base URL from syncConfig. Throws
 * `SyncDisabledError` when sync is off or the URL is empty so each
 * SyncApiService method can fail closed before touching `fetch`. The
 * throw is the same shape callers already handle for `AuthExpiredError`.
 */
async function requireApiBaseUrl(): Promise<string> {
  const url = await resolveApiBaseUrl();
  if (!url) throw new SyncDisabledError();
  return url;
}

export class SyncApiService {
  private activeAbortController: AbortController | null = null;
  private authExpiredListeners: Set<() => void> = new Set();

  onAuthExpired(callback: () => void): () => void {
    this.authExpiredListeners.add(callback);
    return () => this.authExpiredListeners.delete(callback);
  }

  private notifyAuthExpired(): void {
    this.authExpiredListeners.forEach(listener => listener());
  }

  private async request(params: {
    url: string
    options: RequestInit
    timeoutMs: number
    signal?: AbortSignal
  }): Promise<Response> {
    const response = await fetchWithTimeout(params);
    if (response.status === 401) this.notifyAuthExpired();
    return response;
  }

  cancelActiveRequests() {
    if (this.activeAbortController) {
      this.activeAbortController.abort();
      this.activeAbortController = null;
    }
  }

  /**
   * GitHub #47: the SSO binds the access token to the client's DPoP key,
   * so every request has to carry a proof signed with that key. The method
   * and the URL are part of the proof (`htm` and `htu`).
   */
  async getAuthHeaders(params: { contentType?: string; method: string; url: string }): Promise<HeadersInit> {
    const { contentType = 'application/json', method, url } = params;
    const token = await getToken();
    const headers: HeadersInit = { Authorization: `Bearer ${token}` };
    if (contentType) {
      headers['Content-Type'] = contentType;
    }
    (headers as Record<string, string>)['X-Sync-Protocol-Version'] = '2';
    const dpopProof = await createDpopProofHeader({ method, url, accessToken: token });
    if (dpopProof) {
      (headers as Record<string, string>)['DPoP'] = dpopProof;
    }
    return headers;
  }

  async merge(params: { data: Record<string, unknown[]>; timeoutMs?: number; async?: boolean }): Promise<Response> {
    const { data, timeoutMs = 30000, async = false } = params;
    const apiBaseUrl = await requireApiBaseUrl();
    const url = `${apiBaseUrl}/api/sync/merge`;
    const headers = await this.getAuthHeaders({ method: 'POST', url });
    // GitHub #58: the push says which installation it comes from, so the
    // server keeps a merge base per device instead of one shared base.
    const deviceId = await getDeviceId();
    if (async) {
      (headers as Record<string, string>)['X-Async-Merge'] = 'true';
    }
    this.activeAbortController = new AbortController();
    try {
      return this.request({
        url,
        options: {
          method: 'POST',
          headers,
          body: JSON.stringify({ data, device_id: deviceId }),
        },
        timeoutMs,
        signal: this.activeAbortController.signal,
      });
    } finally {
      this.activeAbortController = null;
    }
  }

  async resolveConflict(params: { body: Record<string, unknown>; timeoutMs?: number }): Promise<Response> {
    const { body, timeoutMs = 15000 } = params;
    const apiBaseUrl = await requireApiBaseUrl();
    const url = `${apiBaseUrl}/api/sync/resolve-conflict`;
    const headers = await this.getAuthHeaders({ method: 'POST', url });
    // GitHub #58: the conflict belongs to the device that pushed it, so the
    // resolution has to name that device.
    const deviceId = await getDeviceId();
    return this.request({
      url,
      options: {
        method: 'POST',
        headers,
        body: JSON.stringify({ ...body, device_id: deviceId }),
      },
      timeoutMs,
    });
  }

  async getChanges(params: { lastSync: string; cursor?: string | null; limit?: number; types?: string[] }): Promise<Response> {
    const { lastSync, cursor, limit = 200, types } = params;
    const apiBaseUrl = await requireApiBaseUrl();
    const searchParams = new URLSearchParams({ last_sync: lastSync, limit: String(limit) });
    if (cursor) searchParams.set('cursor', cursor);
    if (types) types.forEach(t => searchParams.append('types[]', t));
    const url = `${apiBaseUrl}/api/sync/changes?${searchParams}`;
    const headers = await this.getAuthHeaders({ method: 'GET', url });
    this.activeAbortController = new AbortController();
    try {
      return this.request({
        url,
        options: { method: 'GET', headers },
        timeoutMs: 30000,
        signal: this.activeAbortController.signal,
      });
    } finally {
      this.activeAbortController = null;
    }
  }

  async fullSync(params: { types?: string[]; since?: number; etag?: string | null } = {}): Promise<Response> {
    const { types, since, etag } = params;
    const apiBaseUrl = await requireApiBaseUrl();
    const searchParams = new URLSearchParams();
    if (types && types.length > 0) {
      types.forEach(t => searchParams.append('types[]', t));
    }
    if (since) {
      searchParams.set('since', String(since));
    }
    const queryString = searchParams.toString();
    const url = queryString ? `${apiBaseUrl}/api/sync/full?${queryString}` : `${apiBaseUrl}/api/sync/full`;
    const headers = await this.getAuthHeaders({ method: 'GET', url });
    if (etag) {
      (headers as Record<string, string>)['If-None-Match'] = etag;
    }
    this.activeAbortController = new AbortController();
    try {
      return this.request({
        url,
        options: { method: 'GET', headers },
        timeoutMs: 60000,
        signal: this.activeAbortController.signal,
      });
    } finally {
      this.activeAbortController = null;
    }
  }

  async resolveConflictsBatch(params: { resolutions: Array<{ entity_type: string; entity_id: string; resolution: string; client_data?: Record<string, unknown> }>; timeoutMs?: number }): Promise<Response> {
    const { resolutions, timeoutMs = 30000 } = params;
    const apiBaseUrl = await requireApiBaseUrl();
    const url = `${apiBaseUrl}/api/sync/resolve-conflicts-batch`;
    const headers = await this.getAuthHeaders({ method: 'POST', url });
    // GitHub #58: the resolution applies to the conflicts of this device.
    const deviceId = await getDeviceId();
    return this.request({
      url,
      options: {
        method: 'POST',
        headers,
        body: JSON.stringify({ resolutions, device_id: deviceId }),
      },
      timeoutMs,
    });
  }

  async getActiveConflicts(params: { entityType?: string; timeoutMs?: number } = {}): Promise<Response> {
    const { entityType, timeoutMs = 15000 } = params;
    const apiBaseUrl = await requireApiBaseUrl();
    // GitHub #58: the conflicts of this device.
    const deviceId = await getDeviceId();
    const searchParams = new URLSearchParams();
    if (entityType) searchParams.set('entity_type', entityType);
    searchParams.set('device_id', deviceId);
    const queryString = searchParams.toString();
    const url = queryString
      ? `${apiBaseUrl}/api/sync/active-conflicts?${queryString}`
      : `${apiBaseUrl}/api/sync/active-conflicts`;
    const headers = await this.getAuthHeaders({ method: 'GET', url });
    return this.request({
      url,
      options: { method: 'GET', headers },
      timeoutMs,
    });
  }

  async getResolvedConflicts(params: { timeoutMs?: number } = {}): Promise<Response> {
    const { timeoutMs = 15000 } = params;
    const apiBaseUrl = await requireApiBaseUrl();
    // GitHub #58: the resolved conflicts of this device.
    const deviceId = await getDeviceId();
    const searchParams = new URLSearchParams();
    searchParams.set('device_id', deviceId);
    const queryString = searchParams.toString();
    const url = `${apiBaseUrl}/api/sync/conflicts?${queryString}`;
    const headers = await this.getAuthHeaders({ method: 'GET', url });
    return this.request({
      url,
      options: { method: 'GET', headers },
      timeoutMs,
    });
  }

  async mergeStatus(params: { jobId: number; timeoutMs?: number }): Promise<Response> {
    const { jobId, timeoutMs = 15000 } = params;
    const apiBaseUrl = await requireApiBaseUrl();
    const url = `${apiBaseUrl}/api/sync/merge-status/${jobId}`;
    const headers = await this.getAuthHeaders({ method: 'GET', url });
    return this.request({
      url,
      options: { method: 'GET', headers },
      timeoutMs,
    });
  }

  async pollMergeUntilComplete(params: { jobId: number; intervalMs?: number; maxAttempts?: number }): Promise<Response> {
    const { jobId, intervalMs = 1000, maxAttempts = 60 } = params;
    for (let i = 0; i < maxAttempts; i++) {
      const response = await this.mergeStatus({ jobId });
      if (!response.ok) {
        return response;
      }
      const body = await response.clone().json();
      if (body.status === 'completed' || body.status === 'error') {
        return response;
      }
      await new Promise(resolve => setTimeout(resolve, intervalMs));
    }
    return new Response(JSON.stringify({ error: 'Polling timeout' }), { status: 408 });
  }
}

export const syncApiService = new SyncApiService();
