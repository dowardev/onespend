// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

import { configDb } from '@/db/controllers/configDb'

/**
 * GitHub #58: the server stores the merge base per installation, so every
 * push has to say which installation it comes from. Without that dimension
 * two devices share one base and a stale device can silently revert a newer
 * change of the other one.
 */
export const DEVICE_ID_KEY = 'sync_device_id'

let cachedDeviceId: string | null = null
let pendingDeviceId: Promise<string> | null = null

/**
 * A random id for this installation. It is not a secret: it only tells the
 * server which merge base belongs to this device.
 */
function generateDeviceId(): string {
  const cryptoApi = globalThis.crypto as Crypto | undefined

  if (cryptoApi && typeof cryptoApi.randomUUID === 'function') {
    return cryptoApi.randomUUID()
  }

  if (cryptoApi && typeof cryptoApi.getRandomValues === 'function') {
    const bytes = cryptoApi.getRandomValues(new Uint8Array(16))

    return Array.from(bytes, (byte) => byte.toString(16).padStart(2, '0')).join('')
  }

  return `dev-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 12)}`
}

/**
 * The stable id of this installation.
 *
 * It is generated once and persisted in the local config database, so it
 * survives restarts and keeps pointing at the same merge base on the server.
 */
export async function getDeviceId(): Promise<string> {
  if (cachedDeviceId) {
    return cachedDeviceId
  }

  if (!pendingDeviceId) {
    pendingDeviceId = (async () => {
      const stored = await configDb.get({ key: DEVICE_ID_KEY })

      if (typeof stored === 'string' && stored.length > 0) {
        cachedDeviceId = stored

        return stored
      }

      const generated = generateDeviceId()

      await configDb.set({ key: DEVICE_ID_KEY, value: generated })
      cachedDeviceId = generated

      return generated
    })()
  }

  try {
    return await pendingDeviceId
  } finally {
    pendingDeviceId = null
  }
}
