// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

// Contract of the scoped overrides of pnpm.
//
// The drain pins the transitive advisories with two-level selectors
// (`parent>child`), so no package is forced across the tree. A selector whose
// parent does not exist in the lockfile is a no-op: it looks like a pin and
// protects nothing, and a pin that points at a version that is not in the
// tree protects nothing either. Both are silent failures, so they are pinned
// here.

import { describe, it, expect } from 'vitest'
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'

const front = resolve(process.cwd())
const workspace = readFileSync(resolve(front, 'pnpm-workspace.yaml'), 'utf8')
const lock = readFileSync(resolve(front, 'pnpm-lock.yaml'), 'utf8')

function overrides(): Record<string, string> {
  const result: Record<string, string> = {}
  let inside = false
  for (const line of workspace.split('\n')) {
    if (/^overrides:\s*$/.test(line)) {
      inside = true
      continue
    }
    if (inside && /^\S/.test(line)) break
    const match = inside && line.match(/^\s+'([^']+)':\s*(\S+)\s*$/)
    if (match) result[match[1]] = match[2]
  }
  return result
}

function lockPackages(): { names: Set<string>; releases: Set<string> } {
  const names = new Set<string>()
  const releases = new Set<string>()
  for (const line of lock.split('\n')) {
    const match = line.match(/^ {2}'?(@?[a-z0-9._/-]+)@([^:']+)'?:?\s*$/)
    if (!match) continue
    names.add(match[1])
    releases.add(`${match[1]}@${match[2]}`)
  }
  return { names, releases }
}

describe('pnpm overrides', () => {
  it('every selector targets a parent that is in the lockfile', () => {
    const packages = lockPackages()
    const dead = Object.keys(overrides()).filter((selector) => !packages.names.has(selector.split('>')[0]))
    expect(dead).toEqual([])
  })

  it('every selector pins a version that is in the lockfile', () => {
    const packages = lockPackages()
    const missing = Object.entries(overrides())
      .filter(([selector, version]) => {
        const child = selector.split('>').pop() ?? selector
        return !packages.releases.has(`${child}@${version}`)
      })
      .map(([selector, version]) => `${selector} -> ${version}`)
    expect(missing).toEqual([])
  })

  it('pins the versions the drain intends', () => {
    expect(overrides()['app-builder-lib>minimatch']).toBe('11.0.10')
    expect(overrides()['app-builder-lib>semver']).toBe('7.8.6')
    expect(overrides()['app-builder-lib>tar']).toBe('8.2.1')
    expect(overrides()['@electron/universal>minimatch']).toBe('11.0.10')
    expect(overrides()['node-gyp>tar']).toBe('8.2.1')
    expect(overrides()['editorconfig>minimatch']).toBe('11.0.10')
    expect(overrides()['js-beautify>glob']).toBe('14.0.7')
    expect(overrides()['workbox-build>glob']).toBe('14.0.7')
    expect(overrides()['@lingo.dev/_sdk>jsdom']).toBe('31.3.0')
    expect(overrides()['lingo.dev>domutils']).toBe('4.1.2')
    expect(overrides()['lingo.dev>htmlparser2']).toBe('12.0.0')
    expect(overrides()['lingo.dev>jsdom']).toBe('31.3.0')
    expect(overrides()['oxfmt>tinypool']).toBe('2.1.2')
  })
})
