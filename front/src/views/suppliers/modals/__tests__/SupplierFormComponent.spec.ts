// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

// The product editor of the supplier form must not wipe the identity of the
// stored product: the sync id and the server metadata of that product are
// what link the local copy with the copy the server knows. A plain
// replacement of the edited product (an object with only the name, the price
// and the image) erased that identity from the stored row.

import { describe, it, expect, vi } from 'vitest';
import { flushPromises, mount } from '@vue/test-utils';
import { createI18n } from 'vue-i18n';
import { IonButton, IonIcon, IonInput } from '@ionic/vue';
import { addOutline } from 'ionicons/icons';
import es from '@/locales/es.json';
import en from '@/locales/en.json';
import SupplierFormComponent from '@/views/suppliers/modals/SupplierFormComponent.vue';
import type { Supplier } from '@/controllers/suppliersController';
import type { Product } from '@/controllers/supplierProductsController';

// Mounting the modal renders the whole Ionic tree (custom elements included),
// which is slower than a plain unit test. The suite runs the files in
// parallel, so the default 5s timeout is too tight when the machine is busy.
vi.setConfig({ testTimeout: 20000 });

const STORED_PRODUCT: Product = {
  id: 'prod-row-1',
  sync_id: 'prod-1',
  serverId: 42,
  supplierId: 'sup-1',
  status: 'synced',
  name: 'Tornillos',
  price: 10,
  imageBase64: null,
};

const SUPPLIER: Supplier = {
  id: 'sup-1',
  sync_id: 'sup-1',
  name: 'Ferretería',
  products: [STORED_PRODUCT],
};

function mountForm(params: { supplier?: Supplier | null } = {}) {
  const i18n = createI18n({
    legacy: false,
    globalInjection: true,
    locale: 'es',
    fallbackLocale: 'en',
    messages: { es, en },
  });

  return mount(SupplierFormComponent, {
    props: { supplier: params.supplier ?? SUPPLIER },
    global: { plugins: [i18n] },
  });
}

async function openProductEditor(wrapper: ReturnType<typeof mountForm>, name: string) {
  const row = wrapper.findAll('ion-item').find((item) => item.text().includes(name));
  expect(row).toBeTruthy();
  await row!.trigger('click');
  await flushPromises();
}

type SavedProduct = {
  name: string;
  sync_id?: string;
  serverId?: number;
  supplierId?: string;
  status?: string;
};

type SavedPayload = { products: SavedProduct[] };

// The emitted payload reaches the test as `unknown`, so it is checked by a
// guard instead of being asserted by a double cast: a cast that crosses
// `unknown` hides the very shape it claims to check, and the assertions
// below would then hold for a payload of any shape.
function isSavedProduct(value: unknown): value is SavedProduct {
  if (typeof value !== 'object' || value === null) return false;
  const product = value as Partial<SavedProduct>;
  return typeof product.name === 'string';
}

function savedPayload(value: unknown): SavedPayload | undefined {
  if (typeof value !== 'object' || value === null) return undefined;
  const raw: unknown = (value as { products?: unknown }).products;
  if (!Array.isArray(raw)) return undefined;
  const products: unknown[] = raw;
  const typed = products.filter(isSavedProduct);
  if (typed.length !== products.length) return undefined;
  return { products: typed };
}

async function saveProduct(wrapper: ReturnType<typeof mountForm>) {
  const save = wrapper.findAllComponents(IonButton).find((button) => button.props('color') === 'primary');
  expect(save).toBeTruthy();
  await save!.trigger('click');
  await flushPromises();
}

describe('SupplierFormComponent · identity of the products', () => {
  it('keeps the sync id and the server metadata of the edited product', async () => {
    const wrapper = mountForm();
    await flushPromises();

    await openProductEditor(wrapper, 'Tornillos');

    // The name of the product lives in the second input of the form (the
    // first one is the name of the supplier).
    const inputs = wrapper.findAllComponents(IonInput);
    await inputs[1].setValue('Tornillos de acero');
    await flushPromises();

    await saveProduct(wrapper);

    (wrapper.vm as unknown as { submit: () => void }).submit();
    await flushPromises();

    const payload = savedPayload(wrapper.emitted('saved')?.[0]?.[0]);

    expect(payload).toBeTruthy();
    expect(payload!.products).toHaveLength(1);
    expect(payload!.products[0].name).toBe('Tornillos de acero');
    expect(payload!.products[0].sync_id).toBe('prod-1');
    expect(payload!.products[0].serverId).toBe(42);
    expect(payload!.products[0].supplierId).toBe('sup-1');
    expect(payload!.products[0].status).toBe('synced');
  });

  it('does not invent server metadata for a product that the user added', async () => {
    const wrapper = mountForm();
    await flushPromises();

    // The button of the list header that carries the "add" icon opens the
    // editor of a new product.
    const add = wrapper.findAllComponents(IonButton).find((button) => {
      const icon = button.findComponent(IonIcon);
      return icon.exists() && icon.props('icon') === addOutline;
    });
    expect(add).toBeTruthy();
    await add!.trigger('click');
    await flushPromises();

    const inputs = wrapper.findAllComponents(IonInput);
    await inputs[1].setValue('Alicate');
    await flushPromises();

    await saveProduct(wrapper);

    (wrapper.vm as unknown as { submit: () => void }).submit();
    await flushPromises();

    const payload = savedPayload(wrapper.emitted('saved')?.[0]?.[0]);

    expect(payload).toBeTruthy();
    expect(payload!.products).toHaveLength(2);
    const added = payload!.products[1];
    expect(added.name).toBe('Alicate');
    expect(added.sync_id).toBeUndefined();
    expect(added.serverId).toBeUndefined();
  });
});
