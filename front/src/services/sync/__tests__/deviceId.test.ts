// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

// GitHub #58: the push names the installation it comes from, so the server
// keeps a merge base per device. Two properties matter here: the id has to
// be stable (it survives a restart and keeps pointing at the same base on
// the server) and it has to travel in the payload of the push.

const { configGetMock, configSetMock } = vi.hoisted(() => ({
  configGetMock: vi.fn(),
  configSetMock: vi.fn(),
}))

vi.mock('@/db/controllers/configDb', () => ({
  configDb: {
    get: configGetMock,
    set: configSetMock,
    delete: vi.fn(),
    getAll: vi.fn(),
  },
}))

const { fetchMock } = vi.hoisted(() => ({ fetchMock: vi.fn() }))

describe('device id (GitHub #58)', () => {
  beforeEach(() => {
    // The device id is cached in the module: a fresh module per test keeps
    // the cases independent.
    vi.resetModules()
    configGetMock.mockReset()
    configSetMock.mockReset()
    fetchMock.mockReset()
    ;(globalThis as { fetch?: unknown }).fetch = fetchMock
  })

  afterEach(() => {
    delete (globalThis as { fetch?: unknown }).fetch
  })

  it('generates an id and stores it when the installation has none', async () => {
    configGetMock.mockResolvedValue(undefined)
    const { getDeviceId, DEVICE_ID_KEY } = await import('../deviceId')

    const id = await getDeviceId()

    expect(typeof id).toBe('string')
    expect(id.length).toBeGreaterThan(0)
    expect(configSetMock).toHaveBeenCalledTimes(1)
    expect(configSetMock).toHaveBeenCalledWith({ key: DEVICE_ID_KEY, value: id })
  })

  it('reuses the stored id of the installation', async () => {
    configGetMock.mockResolvedValue('stored-device-id')
    const { getDeviceId } = await import('../deviceId')

    const id = await getDeviceId()

    expect(id).toBe('stored-device-id')
    expect(configSetMock).not.toHaveBeenCalled()
  })

  it('keeps the same id across calls', async () => {
    configGetMock.mockResolvedValue(undefined)
    const { getDeviceId } = await import('../deviceId')

    const first = await getDeviceId()
    const second = await getDeviceId()

    expect(second).toBe(first)
    expect(configSetMock).toHaveBeenCalledTimes(1)
  })

  it('sends the device id in the merge payload', async () => {
    configGetMock.mockImplementation(async ({ key }: { key: string }) => {
      if (key === 'syncEnabled') return true
      if (key === 'syncServerUrl') return 'https://sync.example.test'
      if (key === 'sync_device_id') return 'device-from-store'
      return undefined
    })
    fetchMock.mockResolvedValue({
      ok: true,
      status: 200,
      json: async () => ({ success: true }),
    } as unknown as Response)

    const { syncApiService } = await import('../SyncApiService')

    await syncApiService.merge({ data: { account: [{ id: 'acc-1' }] } })

    expect(fetchMock).toHaveBeenCalledTimes(1)
    const [url, init] = fetchMock.mock.calls[0] as [string, RequestInit]
    expect(url).toContain('/api/sync/merge')
    const body = JSON.parse(init.body as string)
    expect(body.device_id).toBe('device-from-store')
    expect(body.data).toEqual({ account: [{ id: 'acc-1' }] })
  })
})
