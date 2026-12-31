// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

import { test, expect } from '@playwright/test'

test.describe('Account configuration modal — tied movements', () => {
  test.use({ viewport: { width: 390, height: 844 } })

  test('two movements of the same day and the same creation time are ordered by their id', async ({
    page,
  }) => {
    const pageErrors: string[] = []
    page.on('pageerror', (error) => pageErrors.push(error.message))

    // 1. Create an account to hang the movements of
    await page.goto('/accounts', { waitUntil: 'domcontentloaded' })
    await page.waitForLoadState('networkidle')
    await page.waitForTimeout(800)

    await page.locator('ion-header ion-buttons[slot="end"] ion-button').first().click()
    const createModal = page.locator('ion-modal:has(ion-title:has-text("Crear Cuenta"))')
    await expect(createModal).toBeVisible({ timeout: 10000 })
    await createModal.locator('ion-input >> input').first().fill('Cuenta Desempate')
    await createModal.locator('ion-input >> input').nth(1).fill('1000')
    await createModal
      .locator('ion-buttons[slot="end"] ion-button[data-cy="save-account"]')
      .click()
    await expect(createModal).toBeHidden({ timeout: 10000 })
    await page.waitForTimeout(600)

    // 2. Seed two movements with the same date and the same creation time:
    // the only thing that can order them is their id
    await page.evaluate(async () => {
      const db: any = await new Promise((resolve, reject) => {
        const request = indexedDB.open('OneSpendDB')
        request.onsuccess = () => resolve(request.result)
        request.onerror = () => reject(request.error)
      })

      const accounts: any[] = await new Promise((resolve) => {
        const tx = db.transaction('accounts', 'readonly')
        const request = tx.objectStore('accounts').getAll()
        request.onsuccess = () => resolve(request.result)
      })
      const account = accounts.find((a) => a.name === 'Cuenta Desempate')

      const movements = [
        { sync_id: 'emparejado-a', name: 'Emparejado A', date: '2026-01-10', createdAt: 1000 },
        { sync_id: 'emparejado-b', name: 'Emparejado B', date: '2026-01-10', createdAt: 1000 },
      ]

      const tx = db.transaction('budgetEntries', 'readwrite')
      for (const movement of movements) {
        tx.objectStore('budgetEntries').put({
          ...movement,
          amount: 100,
          entryType: 'egreso',
          paymentType: 'cash',
          accountId: account.sync_id,
          groups: [],
        })
      }
      await new Promise((resolve) => {
        tx.oncomplete = () => resolve(null)
      })
    })

    await page.reload({ waitUntil: 'domcontentloaded' })
    await page.waitForLoadState('networkidle')
    await page.waitForTimeout(1200)

    // 3. Open the modal of the account and read the movements it lists
    const row = page.locator('ion-item', { hasText: 'Cuenta Desempate' }).first()
    await row.click()
    const modal = page.locator('ion-modal:has(ion-title:has-text("Editar"))')
    await expect(modal).toBeVisible({ timeout: 10000 })
    await page.waitForTimeout(1000)

    const movements = await modal.locator('ion-accordion ion-item.agenda-item').allInnerTexts()

    const indexOfA = movements.findIndex((text) => text.includes('Emparejado A'))
    const indexOfB = movements.findIndex((text) => text.includes('Emparejado B'))

    expect(indexOfA).toBeGreaterThanOrEqual(0)
    expect(indexOfB).toBeGreaterThanOrEqual(0)
    // The greatest id is listed first
    expect(indexOfB).toBeLessThan(indexOfA)

    expect(pageErrors).toEqual([])
  })
})
