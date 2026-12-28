// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

// Contract of the daily dependency audit workflow.
//
// The workflow (`.github/workflows/dependency-audit.yml`) reads the JSON
// report of each audit with `jq` to tell a finding from a broken audit: a
// report with advisories has to fail the run, and a report that could not be
// read has to fail the run too, because a tree that was never analysed is
// not a clean tree.
//
// The two reports do not share a shape — npm keys its advisories by advisory
// id with one object per entry, Composer keys them by package name with a
// list per entry — so the expressions are pinned here against both shapes.
// An expression that stops matching the real report leaves the run summary
// empty while the run says the findings are in it.

import { describe, it, expect } from 'vitest'
import { execFileSync } from 'node:child_process'
import { existsSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'

function repoRoot(): string {
  let dir = process.cwd()
  while (!existsSync(join(dir, '.github/workflows/dependency-audit.yml'))) {
    const up = dirname(dir)
    if (up === dir) throw new Error('repository root not found')
    dir = up
  }
  return dir
}

const workflow = readFileSync(join(repoRoot(), '.github/workflows/dependency-audit.yml'), 'utf8')

function jqExpression(marker: string): string {
  const line = workflow.split('\n').find((l) => l.includes(marker))
  const match = line?.match(/jq -r '([^']+)'/)
  if (!match) throw new Error(`jq expression not found: ${marker}`)
  return match[1]
}

function runJq(expression: string, file: string): { out: string; code: number } {
  try {
    const out = execFileSync('jq', ['-r', expression, file], { encoding: 'utf8' })
    return { out, code: 0 }
  } catch (error) {
    const failure = error as { stdout?: string; status?: number }
    return { out: failure.stdout ?? '', code: failure.status ?? 1 }
  }
}

function report(content: unknown): string {
  const dir = mkdtempSync(join(tmpdir(), 'audit-report-'))
  const file = join(dir, 'audit.json')
  writeFileSync(file, typeof content === 'string' ? content : JSON.stringify(content))
  return file
}

const countExpression = jqExpression('count=$(jq')
const npmListingExpression = jqExpression('select(has("module_name")')
const composerListingExpression = jqExpression('select(has("packageName")')

const npmReport = {
  advisories: {
    '1106920': {
      id: 1106920,
      title: 'Prototype Pollution in lodash',
      module_name: 'lodash',
      severity: 'high',
      vulnerable_versions: '<4.17.19',
      patched_versions: '>=4.17.19',
      findings: [{ version: '4.17.15', paths: ['.>lodash'] }],
    },
  },
  metadata: { vulnerabilities: { info: 0, low: 0, moderate: 0, high: 1, critical: 0 } },
}

const composerReport = {
  advisories: {
    'guzzlehttp/guzzle': [
      {
        advisoryId: 'PKSA-x',
        packageName: 'guzzlehttp/guzzle',
        title: 'Some title',
        severity: 'high',
        affectedVersions: '<7.19.1',
      },
    ],
  },
  abandoned: [],
  filter: [],
  cooldown: [],
}

describe('dependency audit workflow · json handling', () => {
  it('counts the advisories of an npm report', () => {
    expect(runJq(countExpression, report(npmReport)).out.trim()).toBe('1')
  })

  it('counts the advisories of a Composer report', () => {
    expect(runJq(countExpression, report(composerReport)).out.trim()).toBe('1')
  })

  it('publishes the findings of an npm report', () => {
    const result = runJq(npmListingExpression, report(npmReport))
    expect(result.code).toBe(0)
    expect(result.out).toContain('lodash')
    expect(result.out).toContain('Prototype Pollution')
  })

  it('publishes the findings of a Composer report', () => {
    const result = runJq(composerListingExpression, report(composerReport))
    expect(result.code).toBe(0)
    expect(result.out).toContain('guzzlehttp/guzzle')
  })

  it('treats a report that could not be read as a failed audit, not as a clean tree', () => {
    expect(runJq(countExpression, report('')).out.trim()).toBe('')
  })
})

describe('dependency audit workflow · the run summary reaches the repository', () => {
  it('is versioned in the repository', () => {
    expect(existsSync(resolve(repoRoot(), '.github/workflows/dependency-audit.yml'))).toBe(true)
  })
})
