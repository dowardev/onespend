// SPDX-FileCopyrightText: 2026 DowarDev
// SPDX-License-Identifier: AGPL-3.0-only
//
// The Play Store and Taptry entries on the Downloads page are live stores:
// both must be enabled (badge + download button) and must open their public
// listing, never a versioned APK URL that breaks between releases.

import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { mount } from '@vue/test-utils';
import { createI18n } from 'vue-i18n';
import es from '@/locales/es.json';
import en from '@/locales/en.json';
import DownloadsPage from '@/views/info/DownloadsPage.vue';

const PLAY_STORE_URL =
  'https://play.google.com/store/apps/details?id=com.dowardev.onespend&hl=es';
const TAPTRY_URL = 'https://taptry.in/app/onespend';

function mountPage(locale: 'es' | 'en' = 'es') {
  const i18n = createI18n({
    legacy: false,
    globalInjection: true,
    locale,
    fallbackLocale: 'en',
    messages: { es, en },
  });

  return mount(DownloadsPage, { global: { plugins: [i18n] } });
}

/**
 * The Ionic accordion renders its `value` as a prop, not as a DOM attribute,
 * so each store block is located by the store name in its header.
 */
function findStoreBlock(wrapper: ReturnType<typeof mountPage>, name: string) {
  const block = wrapper
    .findAll('ion-accordion')
    .find((accordion) => accordion.text().includes(name));

  expect(block, `the ${name} accordion must exist`).toBeTruthy();

  return block!;
}

describe('DownloadsPage · Play Store and Taptry entries', () => {
  let openSpy: ReturnType<typeof vi.spyOn>;

  beforeEach(() => {
    openSpy = vi.spyOn(window, 'open').mockImplementation(() => null);
  });

  afterEach(() => {
    openSpy.mockRestore();
  });

  it('marks the Play Store as available instead of coming soon', () => {
    const wrapper = mountPage();

    const badge = findStoreBlock(wrapper, 'Google Play').find('ion-badge');

    expect(badge.text()).toBe('Disponible');
    expect(badge.text()).not.toBe('Próximamente');
  });

  it('enables the Play Store download button and opens the store listing', async () => {
    const wrapper = mountPage();

    const button = findStoreBlock(wrapper, 'Google Play').find('ion-button');

    expect(button.exists()).toBe(true);
    expect(button.attributes('disabled')).toBeUndefined();

    await button.trigger('click');

    expect(openSpy).toHaveBeenCalledTimes(1);
    expect(openSpy).toHaveBeenCalledWith(PLAY_STORE_URL, '_blank', 'noopener');
  });

  it('marks Taptry as available and enables its download button', () => {
    const wrapper = mountPage();

    const block = findStoreBlock(wrapper, 'Taptry');

    expect(block.find('ion-badge').text()).toBe('Disponible');
    expect(block.find('ion-button').attributes('disabled')).toBeUndefined();
  });

  it('opens the Taptry listing from its download button', async () => {
    const wrapper = mountPage();

    await findStoreBlock(wrapper, 'Taptry').find('ion-button').trigger('click');

    expect(openSpy).toHaveBeenCalledTimes(1);
    expect(openSpy).toHaveBeenCalledWith(TAPTRY_URL, '_blank', 'noopener');
  });

  it('renders both store rows in the active language', () => {
    const english = mountPage('en').text();

    expect(english).toContain('Taptry');
    expect(english).toContain('Android · app store');
    expect(english).toContain('Official Android store');

    const spanish = mountPage('es').text();

    expect(spanish).toContain('Taptry');
    expect(spanish).toContain('Android · tienda de aplicaciones');
    expect(spanish).toContain('Tienda oficial de Android');
  });
});
