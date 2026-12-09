// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

// Coverage of the persistence that lives in the page that opens the account
// configuration modal: the modal only emits events, this page is the one that
// writes the account, applies the new balance and reloads the list.

import { describe, it, expect, beforeEach, vi } from 'vitest';
import { defineComponent } from 'vue';
import { flushPromises, mount } from '@vue/test-utils';
import { createI18n } from 'vue-i18n';
import { IonSearchbar, IonicVue } from '@ionic/vue';
import es from '@/locales/es.json';
import en from '@/locales/en.json';
import AccountsPage from '@/views/suppliers/accounts/AccountsPage.vue';
import AddAccountComponent from '@/views/suppliers/accounts/modals/AddAccountComponent.vue';
import { formatCurrency } from '@/utils/currency';
import type { Account } from '@/stores/accountsStore';

const { state, entries, accountsControllerMock, applyTargetBalance } = vi.hoisted(() => ({
  state: { accounts: [] as Account[] },
  entries: [] as Array<Record<string, unknown>>,
  accountsControllerMock: {
    getAccounts: vi.fn(() => state.accounts),
    getAccountsList: vi.fn(() => []),
    getIsLoading: vi.fn(() => ({ value: false })),
    loadAll: vi.fn(async () => state.accounts),
    addAccount: vi.fn(async () => ({ id: 'acc-1', sync_id: 'acc-1' })),
    updateAccount: vi.fn(async () => ({ id: 'acc-1', sync_id: 'acc-1' })),
    deleteAccount: vi.fn(async () => undefined),
  },
  applyTargetBalance: vi.fn(async () => true),
}));

vi.mock('@/controllers/accountsController', () => ({
  default: accountsControllerMock,
}));

vi.mock('@/controllers/budgetEntriesController', () => ({
  default: {
    getAllEntries: () => entries,
    removeEntry: vi.fn(),
    addIngreso: vi.fn(),
    addEgreso: vi.fn(),
  },
}));

vi.mock('@/composables/useAccountBalance', () => ({
  useAccountBalance: () => ({ applyTargetBalance }),
}));

vi.mock('@/controllers/systemConfigController', () => ({
  default: { getDesignMode: () => false },
}));

vi.mock('vue-router', () => ({
  useRouter: () => ({ push: vi.fn() }),
}));

const ACCOUNT: Account = {
  id: 'acc-1',
  sync_id: 'acc-1',
  name: 'Banco',
  initialBalance: 500,
};

// The page mounts the real modal (whole Ionic tree), which is slower than a
// plain unit test. The suite runs the files in parallel, so the default 5s
// timeout is too tight when the machine is busy.
vi.setConfig({ testTimeout: 20000 });

/**
 * The real `ion-modal` renders nothing in jsdom (it moves its slotted content
 * into the shadow root when it is presented), so the modal would never be
 * mounted and the page could not be tested. The stub keeps the slot and
 * exposes the open state.
 */
const IonModalStub = defineComponent({
  name: 'IonModal',
  props: { isOpen: { type: Boolean, default: false } },
  template: '<div class="modal-stub" :data-open="isOpen ? \'true\' : \'false\'"><slot /></div>',
});

function mountPage() {
  const i18n = createI18n({
    legacy: false,
    globalInjection: true,
    locale: 'es',
    fallbackLocale: 'en',
    messages: { es, en },
  });

  return mount(AccountsPage, {
    // The app registers the Ionic plugin globally (see src/main.ts).
    global: {
      plugins: [i18n, IonicVue],
      stubs: { IonModal: IonModalStub },
    },
  });
}

type PageWrapper = ReturnType<typeof mountPage>;

function openModal(wrapper: PageWrapper) {
  return wrapper.find('ion-header ion-button').trigger('click');
}

function openModalForAccount(wrapper: PageWrapper, name: string) {
  const item = wrapper.findAll('ion-item').find((candidate) => candidate.text().includes(name));

  expect(item, `the account "${name}" must be listed`).toBeTruthy();

  return item!.trigger('click');
}

function modal(wrapper: PageWrapper) {
  return wrapper.findComponent(AddAccountComponent);
}

function isModalOpen(wrapper: PageWrapper) {
  return wrapper.find('.modal-stub').attributes('data-open') === 'true';
}

describe('AccountsPage · persistence of the account configuration modal', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    state.accounts = [{ ...ACCOUNT }];
    entries.length = 0;
  });

  it('loads the accounts when the page is mounted', () => {
    mountPage();

    expect(accountsControllerMock.loadAll).toHaveBeenCalled();
  });

  it('lists the accounts of the store', () => {
    const wrapper = mountPage();

    expect(wrapper.text()).toContain('Banco');
  });

  it('filters the accounts with the search term', async () => {
    const wrapper = mountPage();

    wrapper.findComponent(IonSearchbar).vm.$emit('update:modelValue', 'caj');
    await wrapper.vm.$nextTick();

    expect(wrapper.text()).not.toContain('Banco');
  });

  describe('creating an account', () => {
    it('writes the account and closes the modal', async () => {
      const wrapper = mountPage();

      await openModal(wrapper);
      modal(wrapper).vm.$emit('saved', { name: 'Caja', initialBalance: 100 });
      await flushPromises();

      expect(accountsControllerMock.addAccount).toHaveBeenCalledWith({
        account: { name: 'Caja', initialBalance: 100 },
      });
      expect(accountsControllerMock.updateAccount).not.toHaveBeenCalled();
      expect(isModalOpen(wrapper)).toBe(false);
    });

    it('reloads the accounts after writing', async () => {
      const wrapper = mountPage();

      await openModal(wrapper);
      accountsControllerMock.loadAll.mockClear();

      modal(wrapper).vm.$emit('saved', { name: 'Caja', initialBalance: 100 });
      await flushPromises();

      expect(accountsControllerMock.loadAll).toHaveBeenCalled();
    });
  });

  describe('editing an account', () => {
    it('updates the account instead of creating a new one', async () => {
      const wrapper = mountPage();

      await openModalForAccount(wrapper, 'Banco');
      modal(wrapper).vm.$emit('saved', {
        name: 'Banco Ahorro',
        initialBalance: 500,
        id: 'acc-1',
        sync_id: 'acc-1',
      });
      await flushPromises();

      expect(accountsControllerMock.updateAccount).toHaveBeenCalledWith({
        account: { name: 'Banco Ahorro', initialBalance: 500, id: 'acc-1' },
      });
      expect(accountsControllerMock.addAccount).not.toHaveBeenCalled();
    });

    it('applies the new balance as an adjustment entry', async () => {
      const wrapper = mountPage();

      await openModalForAccount(wrapper, 'Banco');
      modal(wrapper).vm.$emit('saved', {
        name: 'Banco',
        initialBalance: 500,
        id: 'acc-1',
        sync_id: 'acc-1',
        targetBalance: 800,
      });
      await flushPromises();

      expect(applyTargetBalance).toHaveBeenCalledWith({
        accountId: 'acc-1',
        targetBalance: 800,
        currentBalance: 500,
      });
    });

    it('does not apply a balance when the modal does not send one', async () => {
      const wrapper = mountPage();

      await openModalForAccount(wrapper, 'Banco');
      modal(wrapper).vm.$emit('saved', {
        name: 'Banco',
        initialBalance: 500,
        id: 'acc-1',
        sync_id: 'acc-1',
      });
      await flushPromises();

      expect(applyTargetBalance).not.toHaveBeenCalled();
    });

    it('closes the modal after the update', async () => {
      const wrapper = mountPage();

      await openModalForAccount(wrapper, 'Banco');
      modal(wrapper).vm.$emit('saved', {
        name: 'Banco Ahorro',
        initialBalance: 500,
        id: 'acc-1',
        sync_id: 'acc-1',
      });
      await flushPromises();

      expect(isModalOpen(wrapper)).toBe(false);
    });
  });

  describe('deleting an account', () => {
    it('deletes the account, reloads the list and closes the modal', async () => {
      const wrapper = mountPage();

      await openModalForAccount(wrapper, 'Banco');
      modal(wrapper).vm.$emit('delete', 'acc-1');
      await flushPromises();

      expect(accountsControllerMock.deleteAccount).toHaveBeenCalledWith({ id: 'acc-1' });
      expect(accountsControllerMock.loadAll).toHaveBeenCalled();
      expect(isModalOpen(wrapper)).toBe(false);
    });
  });

  describe('the balance shown in the list', () => {
    it('shows the initial balance when the account has no movements', () => {
      const wrapper = mountPage();

      expect(wrapper.text()).toContain(formatCurrency({ value: 500 }));
    });

    it('adds the income and subtracts the expenses of the account', () => {
      entries.push(
        { entryType: 'ingreso', amount: 900, accountId: 'acc-1' },
        { entryType: 'egreso', amount: 300, accountId: 'acc-1' },
      );

      const wrapper = mountPage();

      expect(wrapper.text()).toContain(formatCurrency({ value: 1100 }));
    });

    it('ignores the movements of another account', () => {
      entries.push({ entryType: 'ingreso', amount: 900, accountId: 'acc-2' });

      const wrapper = mountPage();

      expect(wrapper.text()).toContain(formatCurrency({ value: 500 }));
      expect(wrapper.text()).not.toContain(formatCurrency({ value: 1400 }));
    });

    it('ignores the movements that are not attached to an account', () => {
      entries.push({ entryType: 'ingreso', amount: 900, accountId: null });

      const wrapper = mountPage();

      expect(wrapper.text()).toContain(formatCurrency({ value: 500 }));
    });
  });
});
