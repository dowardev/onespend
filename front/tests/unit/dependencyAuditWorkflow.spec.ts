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
//
// `jq` is a requirement of this contract test, not an optional convenience:
// the expressions of the workflow cannot be checked without it, so a missing
// binary is reported as the missing requirement it is instead of crashing
// the suite with an unrelated error code.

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

// The expressions are found by what they do, not by the exact text of the
// line that carries them: the workflow may be reformatted or wrapped, and a
// contract that breaks when a line is reworded says nothing about the
// behaviour it is meant to protect.
function jqExpressions(): string[] {
  const expressions: string[] = []
  const pattern = /jq -r '([^']*)'/g
  let match: RegExpExecArray | null
  while ((match = pattern.exec(workflow)) !== null) expressions.push(match[1])
  return expressions
}

function jqAssignment(variable: string): string {
  const match = workflow.match(new RegExp(`${variable}=\\$\\(jq -r '([^']*)'`))
  if (!match) throw new Error(`the workflow does not compute "${variable}" with jq`)
  return match[1]
}

function jqExpressionReading(needle: string): string {
  const expression = jqExpressions().find((candidate) => candidate.includes(needle))
  if (!expression) throw new Error(`the workflow has no jq expression that reads "${needle}"`)
  return expression
}

function jqIsAvailable(): boolean {
  try {
    execFileSync('jq', ['--version'], { stdio: 'ignore' })
    return true
  } catch {
    return false
  }
}

const jqAvailable = jqIsAvailable()

function runJq(expression: string, file: string): { out: string; code: number } {
  if (!jqAvailable) {
    throw new Error(
      'this contract test needs the jq binary (jq --version): the workflow reads its reports with jq, and the expressions of the workflow cannot be checked without it',
    )
  }
  try {
    const out = execFileSync('jq', ['-r', expression, file], { encoding: 'utf8' })
    return { out, code: 0 }
  } catch (error) {
    const failure = error as { stdout?: string; status?: number }
    return { out: failure.stdout ?? '', code: failure.status ?? 1 }
  }
}

// The status of an audit is decided by the workflow in the shell, and the
// decision is the contract: an unreadable report is an error, a report with
// advisories is a finding, and only a readable report with no advisories
// from a clean audit is clean. The expression is taken from the workflow and
// executed, so what is pinned here is the decision the workflow takes.
function statusExpression(): string {
  const match = workflow.match(/status=\$\((if [^)]*fi)\)/)
  if (!match) throw new Error('the workflow does not compute a status for an audit')
  return match[1]
}

function shellQuote(value: string): string {
  return `'${value.replace(/'/g, `'\\''`)}'`
}

function runStatus(count: string, code: number): string {
  const script = [
    `count=${shellQuote(count)}`,
    `code=${code}`,
    `status=$(${statusExpression()})`,
    'echo "$status"',
  ].join('\n')
  return execFileSync('bash', ['-c', script], { encoding: 'utf8' }).trim()
}

// The final gate of the workflow lets a run through only when both
// lockfiles are clean. It is taken from the workflow and executed, so what
// is pinned here is the decision the workflow takes: counting how many
// comparisons the file carries would also pass on a gate that never fails
// the run, on a gate joined with AND, or on comparisons that only live in a
// comment.
function gateBlock(): string {
  const match = workflow.match(/if \[ "\$frontend_status" != clean \][\s\S]*?\n\s*fi/)
  if (!match) throw new Error('the workflow has no final gate over the two lockfile statuses')
  return match[0]
}

function runGate(frontendStatus: string, backendStatus: string): number {
  const script = [
    `frontend_status=${shellQuote(frontendStatus)}`,
    `backend_composer_status=${shellQuote(backendStatus)}`,
    gateBlock(),
  ].join('\n')
  try {
    execFileSync('bash', ['-c', script], { stdio: 'ignore' })
    return 0
  } catch (error) {
    return (error as { status?: number }).status ?? 1
  }
}

function report(content: unknown): string {
  const dir = mkdtempSync(join(tmpdir(), 'audit-report-'))
  const file = join(dir, 'audit.json')
  writeFileSync(file, typeof content === 'string' ? content : JSON.stringify(content))
  return file
}

const countExpression = jqAssignment('count')
const npmListingExpression = jqExpressionReading('module_name')
const composerListingExpression = jqExpressionReading('packageName')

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

  it('cannot read a report that is not a report', () => {
    expect(runJq(countExpression, report('')).out.trim()).toBe('')
  })
})

describe('dependency audit workflow · the decision of the run', () => {
  it('treats a report that could not be read as a failed audit, not as a clean tree', () => {
    // The count of an unreadable report is empty, and an empty count is an
    // error: the tree was never analysed, so the run has to say so.
    expect(runJq(countExpression, report('')).out.trim()).toBe('')
    expect(runStatus('', 0)).toBe('error')
  })

  it('fails the run when a report carries advisories', () => {
    expect(runStatus('2', 1)).toBe('advisories')
  })

  it('passes the run only when a readable report carries no advisories', () => {
    expect(runStatus('0', 0)).toBe('clean')
  })

  it('fails the run when the audit failed without reporting findings', () => {
    expect(runStatus('0', 1)).toBe('error')
  })

  it('fails the run when a lockfile is not clean', () => {
    // The gate of the workflow only lets a run through when both lockfiles
    // are clean, so a broken audit cannot pass as a silent success.
    expect(runGate('clean', 'clean')).toBe(0)
    expect(runGate('error', 'clean')).not.toBe(0)
    expect(runGate('clean', 'advisories')).not.toBe(0)
    expect(runGate('error', 'error')).not.toBe(0)
  })
})

describe('dependency audit workflow · the run summary reaches the repository', () => {
  it('is versioned in the repository', () => {
    expect(existsSync(resolve(repoRoot(), '.github/workflows/dependency-audit.yml'))).toBe(true)
  })
})
