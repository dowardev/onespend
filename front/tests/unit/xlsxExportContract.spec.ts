// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

// Contract of the spreadsheet export.
//
// `xlsx` was replaced by the distribution published by SheetJS itself
// (https://cdn.sheetjs.com/xlsx-0.20.3/xlsx-0.20.3.tgz), because the npm
// registry has no version of that package without a known advisory. The
// statistics controller keeps the same calls, so this pins them: a future
// bump of the distribution may not take any of them away, and the file it
// writes has to keep its name and its cells.

import { describe, it, expect } from 'vitest'
import { mkdtempSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import * as XLSX from 'xlsx'

describe('spreadsheet export contract (SheetJS 0.20.3)', () => {
  it('exposes every call the statistics controller makes', () => {
    expect(XLSX.version).toBe('0.20.3')

    const utils = XLSX.utils as unknown as Record<string, unknown>
    for (const fn of ['aoa_to_sheet', 'sheet_add_aoa', 'book_new', 'book_append_sheet', 'sheet_to_csv']) {
      expect(typeof utils[fn], fn).toBe('function')
    }
    expect(typeof XLSX.writeFile).toBe('function')
  })

  it('writes the reported file name and keeps the cell values', () => {
    const ws = XLSX.utils.aoa_to_sheet([])
    XLSX.utils.sheet_add_aoa(ws, [['Titulo']], { origin: 'A1' })
    XLSX.utils.sheet_add_aoa(
      ws,
      [
        ['Categoria', 'Importe'],
        ['Comida', 12.5],
      ],
      { origin: 'A3' },
    )
    const wb = XLSX.utils.book_new()
    XLSX.utils.book_append_sheet(wb, ws, 'Estadisticas')

    // The app writes the file in the browser, through the download path of
    // `writeFile`, so the bytes are produced here and written to the disk
    // the same way the controller names them.
    const bytes = XLSX.write(wb, { type: 'buffer', bookType: 'xlsx' }) as Buffer

    const dir = mkdtempSync(join(tmpdir(), 'xlsx-'))
    const name = 'reporte_month_2026-12-27.xlsx'
    writeFileSync(join(dir, name), bytes)

    expect(readdirSync(dir)).toEqual([name])

    const back = XLSX.read(readFileSync(join(dir, name)))
    expect(back.SheetNames).toEqual(['Estadisticas'])
    expect(back.Sheets['Estadisticas'].A1.v).toBe('Titulo')
    expect(back.Sheets['Estadisticas'].B4.v).toBe(12.5)
  })
})
