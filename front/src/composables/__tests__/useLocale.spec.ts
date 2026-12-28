// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

// Contract of the locale composable when the app has no vue-i18n plugin.
//
// Several unit tests mount a component without installing the plugin, and
// the global setup attaches a real i18n instance to `globalThis.__i18n` so
// the composable has something to read. The composable used to trust the
// shape of that instance, so a double that does not expose a reactive
// locale failed later as an unreadable ref, far from the cause. The shape
// is checked where the instance is taken, and the failure says what is
// missing.

import { describe, it, expect, afterEach } from 'vitest';
import { ref } from 'vue';
import { useLocale } from '@/composables/useLocale';

type GlobalWithI18n = typeof globalThis & {
  __i18n?: { global: { t: (key: string) => string; locale: unknown } };
};

const globalWithI18n = globalThis as GlobalWithI18n;
const attached = globalWithI18n.__i18n;

afterEach(() => {
  globalWithI18n.__i18n = attached;
});

describe('useLocale · the instance the test setup attaches', () => {
  it('fails with an explicit error when no instance is attached', () => {
    globalWithI18n.__i18n = undefined;

    expect(() => useLocale()).toThrowError('useLocale requires vue-i18n to be installed');
  });

  it('fails with an explicit error when the attached instance has no reactive locale', () => {
    globalWithI18n.__i18n = { global: { t: (key: string) => key, locale: 'es' } };

    expect(() => useLocale()).toThrowError('the attached i18n instance exposes no reactive locale');
  });

  it('fails with an explicit error when the attached locale is a plain object instead of a ref', () => {
    globalWithI18n.__i18n = { global: { t: (key: string) => key, locale: { value: 'es' } } };

    expect(() => useLocale()).toThrowError('the attached i18n instance exposes no reactive locale');
  });

  it('reads the locale from the reactive ref of the attached instance', () => {
    const locale = ref('es');
    globalWithI18n.__i18n = { global: { t: (key: string) => key, locale } };

    const { locale: current } = useLocale();
    expect(current.value).toBe('es');

    locale.value = 'en';
    expect(current.value).toBe('en');
  });
});
