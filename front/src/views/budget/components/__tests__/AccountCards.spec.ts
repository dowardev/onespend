// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

// Coverage of the account modal wiring in the budget area. `AccountCards.vue`
// is the second consumer of the same modal (`AccountsPage.vue` is the first)
// and it owns a different persistence contract: it detaches the movements of
// the account before deleting it, and it only applies a new balance when the
// account already existed.

import { describe, it, expect, beforeEach, vi } from 'vitest';
import { defineComponent } from 'vue';
import { flushPromises, mount } from '@vue/test-utils';
import { createI18n } from 'vue-i18n';
import { IonicVue } from '@ionic/vue';
import es from '@/locales/es.json';
import en from '@/locales/en.json';
import AccountCards from '@/views/budget/components/AccountCards.vue';
import AddAccountComponent from '@/views/suppliers/accounts/modals/AddAccountComponent.vue';
import type { AccountWithBalance } from '@/utils/budgetTypes';

const { entries, accountsControllerMock, budgetEntriesControllerMock, applyTargetBalance } =
  vi.hoisted(() => ({
    entries: [] as Array<Record<string, unknown>>,
    accountsControllerMock: {
      getAccounts: vi.fn(() => []),
      loadAll: vi.fn(async () => []),
      addAccount: vi.fn(async () => ({ id: 'acc-1', sync_id: 'acc-1' })),
      updateAccount: vi.fn(async () => ({ id: 'acc-1', sync_id: 'acc-1' })),
      deleteAccount: vi.fn(async () => undefined),
    },
    budgetEntriesControllerMock: {
      // The card reads the movements of the modal with `getAllEntries` and
      // detaches them with `getEntries`: two different sources, as in
      // production.
      getAllEntries: vi.fn(() => entries),
      getEntries: vi.fn(() => entries),
      updateIngreso: vi.fn(async () => undefined),
    },
    applyTargetBalance: vi.fn(async () => true),
  }));

vi.mock('@/controllers/accountsController', () => ({
  default: accountsControllerMock,
}));

vi.mock('@/controllers/budgetEntriesController', () => ({
  default: budgetEntriesControllerMock,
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

const ACCOUNT: AccountWithBalance = {
  id: 'acc-1',
  sync_id: 'acc-1',
  name: 'Banco',
  initialBalance: 500,
  balance: 500,
  ingresos: 0,
  egresos: 0,
};

// The card mounts the real modal (whole Ionic tree), which is slower than a
// plain unit test. The suite runs the files in parallel, so the default 5s
// timeout is too tight when the machine is busy.
vi.setConfig({ testTimeout: 20000 });

/**
 * The real `ion-modal` renders nothing in jsdom (its slot is mounted only when
 * the overlay is presented), so the modal would never be mounted and the card
 * could not be tested. The stub keeps the slot and exposes the open state.
 */
const IonModalStub = defineComponent({
  name: 'IonModal',
  props: { isOpen: { type: Boolean, default: false } },
  template: '<div class="modal-stub" :data-open="isOpen ? \'true\' : \'false\'"><slot /></div>',
});

function mountCards(accounts: AccountWithBalance[] = [ACCOUNT]) {
  const i18n = createI18n({
    legacy: false,
    globalInjection: true,
    locale: 'es',
    fallbackLocale: 'en',
    messages: { es, en },
  });

  return mount(AccountCards, {
    props: { accounts },
    global: {
      plugins: [i18n, IonicVue],
      stubs: { IonModal: IonModalStub, AccountBarChart: true },
    },
  });
}

type CardsWrapper = ReturnType<typeof mountCards>;

function modal(wrapper: CardsWrapper) {
  return wrapper.findComponent(AddAccountComponent);
}

function openModal(wrapper: CardsWrapper) {
  const button = wrapper
    .findAll('ion-button')
    .find((candidate) => candidate.attributes('slot') === 'end');

  expect(button, 'the card must have an add button').toBeTruthy();

  return button!.trigger('click');
}

function openModalForAccount(wrapper: CardsWrapper, name: string) {
  const item = wrapper.findAll('ion-item').find((candidate) => candidate.text().includes(name));

  expect(item, `the account "${name}" must be listed`).toBeTruthy();

  return item!.trigger('click');
}

function isModalOpen(wrapper: CardsWrapper) {
  return wrapper.find('.modal-stub').attributes('data-open') === 'true';
}

describe('AccountCards · persistence of the account configuration modal', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    entries.length = 0;
    budgetEntriesControllerMock.getAllEntries.mockReturnValue(entries);
    budgetEntriesControllerMock.getEntries.mockReturnValue(entries);
  });

  describe('creating an account', () => {
    it('writes the account and closes the modal', async () => {
      const wrapper = mountCards();

      await openModal(wrapper);
      modal(wrapper).vm.$emit('saved', { name: 'Caja', initialBalance: 100 });
      await flushPromises();

      expect(accountsControllerMock.addAccount).toHaveBeenCalledWith({
        account: { name: 'Caja', initialBalance: 100 },
      });
      expect(accountsControllerMock.updateAccount).not.toHaveBeenCalled();
      expect(isModalOpen(wrapper)).toBe(false);
    });

    it('does not apply a new balance to an account that does not exist yet', async () => {
      const wrapper = mountCards();

      await openModal(wrapper);
      modal(wrapper).vm.$emit('saved', { name: 'Caja', initialBalance: 100, targetBalance: 800 });
      await flushPromises();

      expect(applyTargetBalance).not.toHaveBeenCalled();
    });
  });

  describe('editing an account', () => {
    it('updates the account instead of creating a new one', async () => {
      const wrapper = mountCards();

      await openModalForAccount(wrapper, 'Banco');
      modal(wrapper).vm.$emit('saved', {
        name: 'Banco Ahorro',
        initialBalance: 500,
        id: 'acc-1',
        sync_id: 'acc-1',
      });
      await flushPromises();

      expect(accountsControllerMock.updateAccount).toHaveBeenCalledWith({
        account: {
          name: 'Banco Ahorro',
          initialBalance: 500,
          id: 'acc-1',
          sync_id: 'acc-1',
        },
      });
      expect(accountsControllerMock.addAccount).not.toHaveBeenCalled();
    });

    it('applies the new balance against the balance of the account', async () => {
      const wrapper = mountCards();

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

    it('reloads the accounts after the update', async () => {
      const wrapper = mountCards();

      await openModalForAccount(wrapper, 'Banco');
      accountsControllerMock.loadAll.mockClear();

      modal(wrapper).vm.$emit('saved', {
        name: 'Banco Ahorro',
        initialBalance: 500,
        id: 'acc-1',
        sync_id: 'acc-1',
      });
      await flushPromises();

      expect(accountsControllerMock.loadAll).toHaveBeenCalled();
    });
  });

  describe('the movements of the account', () => {
    it('shows the movements it reads from getAllEntries', async () => {
      entries.push({
        id: 'entry-1',
        date: '2026-01-10',
        entryType: 'ingreso',
        amount: 100,
        accountId: 'acc-1',
        createdAt: 10,
        name: 'Salario',
      });
      const wrapper = mountCards();

      await openModalForAccount(wrapper, 'Banco');

      expect(modal(wrapper).props('transactions')).toEqual([
        {
          id: 'entry-1',
          date: '2026-01-10',
          type: 'ingreso',
          amount: 100,
          createdAt: 10,
          name: 'Salario',
        },
      ]);
    });
  });

  describe('deleting an account', () => {
    it('detaches the movements of the account and deletes it', async () => {
      entries.push({ id: 'entry-1', accountId: 'acc-1' });
      const wrapper = mountCards();

      await openModalForAccount(wrapper, 'Banco');
      modal(wrapper).vm.$emit('delete', 'acc-1');
      await flushPromises();

      expect(budgetEntriesControllerMock.updateIngreso).toHaveBeenCalledWith({
        id: 'entry-1',
        changes: { accountId: null },
      });
      expect(accountsControllerMock.deleteAccount).toHaveBeenCalledWith({ id: 'acc-1' });
      expect(isModalOpen(wrapper)).toBe(false);
    });

    it('leaves the movements of other accounts untouched', async () => {
      entries.push({ id: 'entry-1', accountId: 'acc-2' });
      const wrapper = mountCards();

      await openModalForAccount(wrapper, 'Banco');
      modal(wrapper).vm.$emit('delete', 'acc-1');
      await flushPromises();

      expect(budgetEntriesControllerMock.updateIngreso).not.toHaveBeenCalled();
      expect(accountsControllerMock.deleteAccount).toHaveBeenCalledWith({ id: 'acc-1' });
    });

    it('detaches the movements it reads from getEntries and not from getAllEntries', async () => {
      // The detachment walks `getEntries`, the movements of the modal come
      // from `getAllEntries`: a movement that only `getAllEntries` knows is
      // shown in the modal but never detached.
      entries.push({ id: 'entry-1', accountId: 'acc-1' });
      budgetEntriesControllerMock.getEntries.mockReturnValue([]);
      const wrapper = mountCards();

      await openModalForAccount(wrapper, 'Banco');
      modal(wrapper).vm.$emit('delete', 'acc-1');
      await flushPromises();

      expect(budgetEntriesControllerMock.updateIngreso).not.toHaveBeenCalled();
      expect(accountsControllerMock.deleteAccount).toHaveBeenCalledWith({ id: 'acc-1' });
    });
  });
});
