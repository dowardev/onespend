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
//
// A parent may carry its own version (`parent@version>child`) when two
// versions of the same parent need different children: glob 14 needs the
// patched minimatch and glob 7, of rimraf 2, keeps the minimatch 3 it calls
// as a function. The version of the parent is checked as well, so a selector
// that names a parent version which is not in the tree also fails here.
//
// The checks below are only worth anything if they really read the two
// files, so both readers refuse to return an empty result: an override file
// that no longer parses, or a lockfile whose keys do not look like the ones
// the lockfile has, would otherwise turn every check into a pass that
// checks nothing.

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
  if (Object.keys(result).length === 0) {
    throw new Error('no scoped override was parsed out of pnpm-workspace.yaml')
  }
  return result
}

function parentOf(selector: string): { name: string; version?: string } {
  const raw = selector.split('>')[0] ?? selector
  const at = raw.lastIndexOf('@')
  if (at > 0) return { name: raw.slice(0, at), version: raw.slice(at + 1) }
  return { name: raw }
}

function lockPackages(): { names: Set<string>; releases: Set<string> } {
  const names = new Set<string>()
  const releases = new Set<string>()
  for (const line of lock.split('\n')) {
    // The lockfile keys every resolved package as `name@version`, with the
    // indentation pnpm uses for the section it belongs to.
    const match = line.match(/^\s+'?([^'\s:]+)'?:\s*$/)
    if (!match) continue
    const key = match[1]
    const at = key.lastIndexOf('@')
    if (at <= 0) continue
    const name = key.slice(0, at)
    const version = key.slice(at + 1)
    if (!version) continue
    names.add(name)
    releases.add(`${name}@${version}`)
  }
  if (names.size === 0) {
    throw new Error('no package was parsed out of pnpm-lock.yaml')
  }
  return { names, releases }
}

// The `snapshots:` section of the lockfile is what the install actually
// resolves: each parent appears there with the exact version of every
// dependency it gets. The `packages:` section only says which releases exist,
// so a pin whose version is somewhere in the tree can pass a check that reads
// it, even when the parent does not resolve that version.
function snapshotDependencies(): Map<string, Map<string, string>> {
  const start = lock.indexOf('\nsnapshots:\n')
  if (start < 0) {
    throw new Error('no snapshots section was parsed out of pnpm-lock.yaml')
  }
  const result = new Map<string, Map<string, string>>()
  let key: string | null = null
  let dependencies: Map<string, string> | null = null
  let inside = false
  for (const line of lock.slice(start + '\nsnapshots:\n'.length).split('\n')) {
    if (/^\S/.test(line)) break
    const parent = line.match(/^ {2}'?([^'\s:]+)'?:\s*$/)
    if (parent) {
      key = parent[1]
      dependencies = new Map<string, string>()
      result.set(key, dependencies)
      inside = false
      continue
    }
    if (/^ {4}dependencies:\s*$/.test(line)) {
      inside = true
      continue
    }
    if (/^ {4}\S/.test(line)) {
      inside = false
      continue
    }
    const dependency = inside && line.match(/^ {6}'?([^'\s:]+)'?:\s*(\S+)\s*$/)
    if (dependency && key && dependencies) dependencies.set(dependency[1], dependency[2])
  }
  if (result.size === 0) {
    throw new Error('no snapshot was parsed out of pnpm-lock.yaml')
  }
  return result
}

// The name of a package inside a snapshot key. The version of a snapshot may
// carry a peer suffix (`name@1.0.0_peer@2.0.0`), so the name is what comes
// before the first `@` that is not the scope of the package.
function snapshotName(key: string): string {
  const match = key.match(/^(@?[^@]+)@/)
  return match ? match[1] : key
}

function compareVersions(left: string, right: string): number {
  const a = left.split('.').map((part) => Number.parseInt(part, 10) || 0)
  const b = right.split('.').map((part) => Number.parseInt(part, 10) || 0)
  for (let index = 0; index < Math.max(a.length, b.length); index++) {
    const difference = (a[index] ?? 0) - (b[index] ?? 0)
    if (difference !== 0) return difference
  }
  return 0
}

describe('pnpm overrides', () => {
  it('reads the lockfile the checks below depend on', () => {
    const packages = lockPackages()
    expect(packages.names.size).toBeGreaterThan(100)
  })

  it('every selector targets a parent that is in the lockfile', () => {
    const packages = lockPackages()
    const dead = Object.keys(overrides()).filter((selector) => !packages.names.has(parentOf(selector).name))
    expect(dead).toEqual([])
  })

  it('every selector that names a parent version points at that version', () => {
    const packages = lockPackages()
    const missing = Object.keys(overrides())
      .map(parentOf)
      .filter((parent) => Boolean(parent.version))
      .filter((parent) => {
        const exact = `${parent.name}@${parent.version}`
        return ![...packages.releases].some((release) => release === exact || release.startsWith(`${exact}(`))
      })
      .map((parent) => `${parent.name}@${parent.version}`)
    expect(missing).toEqual([])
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
    expect(overrides()['app-builder-lib>minimatch']).toBe('11.0.25')
    expect(overrides()['app-builder-lib>semver']).toBe('7.8.6')
    expect(overrides()['app-builder-lib>tar']).toBe('8.2.2')
    expect(overrides()['@electron/universal>minimatch']).toBe('11.0.25')
    expect(overrides()['node-gyp>tar']).toBe('8.2.2')
    expect(overrides()['editorconfig>minimatch']).toBe('11.0.25')
    expect(overrides()['@capacitor/cli>tar']).toBe('8.2.2')
    expect(overrides()['glob@15.0.14>minimatch']).toBe('11.0.26')
    expect(overrides()['lingo.dev>minimatch']).toBe('11.0.25')
    expect(overrides()['js-beautify>glob']).toBe('15.0.14')
    expect(overrides()['workbox-build>glob']).toBe('15.0.14')
    expect(overrides()['lingo.dev>glob']).toBe('15.0.14')
    expect(overrides()['@lingo.dev/_sdk>jsdom']).toBe('31.3.0')
    expect(overrides()['lingo.dev>domutils']).toBe('4.1.2')
    expect(overrides()['lingo.dev>htmlparser2']).toBe('12.0.0')
    expect(overrides()['lingo.dev>jsdom']).toBe('31.3.0')
    expect(overrides()['oxfmt>tinypool']).toBe('2.1.2')
  })

  it('every parent of a glob pin resolves exactly the version that is pinned', () => {
    const dependencies = snapshotDependencies()
    // The pins come from the overrides and not from a fixed list, so a glob
    // pin added later is checked as well.
    const pins = Object.keys(overrides()).filter((selector) => {
      const child = selector.split('>').pop() ?? selector
      return child === 'glob' || parentOf(selector).name === 'glob'
    })
    expect(pins.length).toBeGreaterThan(0)
    const wrong: string[] = []
    const unresolved: string[] = []
    for (const selector of pins) {
      const parent = parentOf(selector)
      const child = selector.split('>').pop() ?? selector
      const pinned = overrides()[selector]
      let seen = false
      for (const [key, resolved] of dependencies) {
        if (snapshotName(key) !== parent.name) continue
        // A selector that names the version of the parent speaks about that
        // release only; the other releases of the same package keep theirs.
        if (parent.version) {
          const exact = `${parent.name}@${parent.version}`
          if (key !== exact && !key.startsWith(`${exact}(`)) continue
        }
        seen = true
        if (resolved.get(child) !== pinned) {
          wrong.push(`${selector} -> ${key} resolves ${resolved.get(child)}`)
        }
      }
      // A parent that the lockfile does not resolve would leave the loop
      // above empty, and the check would pass without checking anything.
      if (!seen) unresolved.push(selector)
    }
    expect(wrong).toEqual([])
    expect(unresolved).toEqual([])
  })

  it('no vulnerable glob release is left in the lockfile', () => {
    const releases = [...lockPackages().releases]
      .filter((release) => snapshotName(release) === 'glob')
      .map((release) => release.slice('glob@'.length))
    // The glob 7 of rimraf 2 and of the asar packaging is called as a
    // function and no advisory reaches it; every other release of glob has to
    // be outside the range of the four advisories, which ends at 15.0.13.
    const vulnerable = releases.filter(
      (release) => !release.startsWith('7.') && compareVersions(release, '15.0.14') < 0
    )
    expect(vulnerable).toEqual([])
  })
})
