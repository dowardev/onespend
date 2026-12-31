// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

// Unit coverage for the account configuration modal: the full-page modal that
// creates a new account and edits an existing one (name, balances, delete and
// the movements of the account).

import { describe, it, expect, beforeEach, vi } from 'vitest';
import { flushPromises, mount } from '@vue/test-utils';
import { createI18n } from 'vue-i18n';
import { IonAlert, IonButton, IonInput } from '@ionic/vue';
import es from '@/locales/es.json';
import en from '@/locales/en.json';
import AddAccountComponent from '@/views/suppliers/accounts/modals/AddAccountComponent.vue';
import { formatCurrency } from '@/utils/currency';
import type { Account } from '@/stores/accountsStore';
import type { TransactionRow } from '@/types/account';

const { routerPush, removeEntryMock } = vi.hoisted(() => ({
  routerPush: vi.fn(),
  removeEntryMock: vi.fn(async () => undefined),
}));

vi.mock('vue-router', () => ({
  useRouter: () => ({ push: routerPush }),
}));

vi.mock('@/controllers/budgetEntriesController', () => ({
  default: { removeEntry: removeEntryMock },
}));

// Mounting the modal renders the whole Ionic tree (custom elements included),
// which is slower than a plain unit test. The suite runs the files in
// parallel, so the default 5s timeout is too tight when the machine is busy.
vi.setConfig({ testTimeout: 20000 });

const ACCOUNT: Account = {
  id: 'acc-1',
  sync_id: 'acc-1',
  name: 'Banco',
  initialBalance: 500,
};

const TRANSACTIONS: TransactionRow[] = [
  { id: 'tx-1', date: '2026-01-10', type: 'ingreso', amount: 1000, createdAt: 1, name: 'Salario' },
  { id: 'tx-2', date: '2026-01-11', type: 'egreso', amount: 200, createdAt: 2, name: 'Compra' },
];

/**
 * The movements of three days whose dates do not follow their creation time:
 * the applied balance is the newest movement of the account even when it is
 * dated before the others, so the days must follow the newest movement they
 * contain and not their date.
 */
const ORDERED_TRANSACTIONS: TransactionRow[] = [
  { id: 'tx-1', date: '2026-01-10', type: 'ingreso', amount: 1000, createdAt: 1, name: 'Salario' },
  { id: 'tx-2', date: '2026-01-10', type: 'ingreso', amount: 100, createdAt: 2, name: 'Bono' },
  { id: 'tx-3', date: '2026-01-20', type: 'egreso', amount: 200, createdAt: 3, name: 'Compra' },
  { id: 'tx-4', date: '2026-01-05', type: 'ingreso', amount: 50, createdAt: 4, name: 'Ajuste' },
];

function mountModal(params: { account?: Account | null; transactions?: TransactionRow[] } = {}) {
  const i18n = createI18n({
    legacy: false,
    globalInjection: true,
    locale: 'es',
    fallbackLocale: 'en',
    messages: { es, en },
  });

  return mount(AddAccountComponent, {
    props: {
      account: params.account ?? null,
      transactions: params.transactions ?? [],
      currentBalance: 500,
    },
    global: { plugins: [i18n] },
  });
}

type ModalWrapper = ReturnType<typeof mountModal>;

function inputs(wrapper: ModalWrapper) {
  return wrapper.findAllComponents(IonInput);
}

/**
 * The name is always the first field of the form. The real `ion-input` emits
 * the raw text of the field, so the tests do the same.
 */
function setName(wrapper: ModalWrapper, value: string) {
  inputs(wrapper)[0].vm.$emit('update:modelValue', value);
}

/** The second field is the initial balance when creating, the new balance when editing. */
function setSecondField(wrapper: ModalWrapper, value: string) {
  inputs(wrapper)[1].vm.$emit('update:modelValue', value);
}

function saveButton(wrapper: ModalWrapper) {
  const button = wrapper
    .findAllComponents(IonButton)
    .find((candidate) => candidate.attributes('data-cy') === 'save-account');

  expect(button, 'the save button must exist').toBeTruthy();

  return button!;
}

/**
 * The disabled state of an `ion-button` is a property of the custom element,
 * not a DOM attribute, so it is read from the component props.
 */
function isSaveDisabled(wrapper: ModalWrapper) {
  return Boolean(saveButton(wrapper).props('disabled'));
}

function alertButtons(wrapper: ModalWrapper, index: number) {
  const alert = wrapper.findAllComponents(IonAlert)[index];

  return alert.props('buttons') as Array<{
    text: string;
    role?: string;
    handler?: () => void;
  }>;
}

function movementRow(wrapper: ModalWrapper, name: string) {
  const row = wrapper.findAll('.agenda-item').find((item) => item.text().includes(name));

  expect(row, `the movement "${name}" must be listed`).toBeTruthy();

  return row!;
}

describe('AddAccountComponent · account configuration modal', () => {
  beforeEach(() => {
    routerPush.mockClear();
    removeEntryMock.mockClear();
  });

  describe('create mode', () => {
    it('renders the create title and no delete action', () => {
      const wrapper = mountModal();

      expect(wrapper.find('ion-title').text()).toBe('Crear Cuenta');
      expect(wrapper.find('[data-cy="delete-account"]').exists()).toBe(false);
    });

    it('asks for the initial balance', () => {
      const wrapper = mountModal();

      expect(inputs(wrapper)).toHaveLength(2);
      expect(inputs(wrapper)[1].props('label')).toBe('Balance inicial');
    });

    it('keeps the save action disabled until the name is filled', async () => {
      const wrapper = mountModal();

      expect(isSaveDisabled(wrapper)).toBe(true);

      setName(wrapper, 'Banco');
      await wrapper.vm.$nextTick();

      expect(isSaveDisabled(wrapper)).toBe(false);
    });

    it('keeps the save action disabled with a negative balance', async () => {
      const wrapper = mountModal();

      setName(wrapper, 'Banco');
      setSecondField(wrapper, '-50');
      await wrapper.vm.$nextTick();

      expect(isSaveDisabled(wrapper)).toBe(true);
    });

    it('keeps the save action disabled with a balance that is not a number', async () => {
      const wrapper = mountModal();

      setName(wrapper, 'Banco');
      setSecondField(wrapper, 'abc');
      await wrapper.vm.$nextTick();

      expect(isSaveDisabled(wrapper)).toBe(true);
    });

    it('keeps the save action disabled with a name longer than 255 characters', async () => {
      const wrapper = mountModal();

      setName(wrapper, 'a'.repeat(256));
      await wrapper.vm.$nextTick();

      expect(isSaveDisabled(wrapper)).toBe(true);
    });

    it('does not emit saved while the form is invalid', async () => {
      const wrapper = mountModal();

      await saveButton(wrapper).trigger('click');
      await flushPromises();

      expect(wrapper.emitted('saved')).toBeUndefined();
    });

    it('emits saved with the name and the initial balance', async () => {
      const wrapper = mountModal();

      setName(wrapper, 'Banco');
      setSecondField(wrapper, '100');
      await wrapper.vm.$nextTick();

      await saveButton(wrapper).trigger('click');
      await flushPromises();

      expect(wrapper.emitted('saved')).toEqual([[{ name: 'Banco', initialBalance: 100 }]]);
    });
  });

  describe('edit mode', () => {
    it('renders the edit title and the delete action', () => {
      const wrapper = mountModal({ account: ACCOUNT });

      expect(wrapper.find('ion-title').text()).toBe('Editar Cuenta');
      expect(wrapper.find('[data-cy="delete-account"]').exists()).toBe(true);
    });

    it('asks for the new balance instead of the initial one', () => {
      const wrapper = mountModal({ account: ACCOUNT });

      expect(inputs(wrapper)[1].props('label')).toBe('Aplicar nuevo saldo');
    });

    it('keeps the save action disabled when the name is cleared', async () => {
      const wrapper = mountModal({ account: ACCOUNT });

      expect(isSaveDisabled(wrapper)).toBe(false);

      setName(wrapper, '');
      await wrapper.vm.$nextTick();

      expect(isSaveDisabled(wrapper)).toBe(true);
    });

    it('emits saved with the id, the sync id and the new balance', async () => {
      const wrapper = mountModal({ account: ACCOUNT });

      setName(wrapper, 'Banco Ahorro');
      setSecondField(wrapper, '800');
      await wrapper.vm.$nextTick();

      await saveButton(wrapper).trigger('click');
      await flushPromises();

      expect(wrapper.emitted('saved')).toEqual([
        [
          {
            name: 'Banco Ahorro',
            initialBalance: 500,
            id: 'acc-1',
            sync_id: 'acc-1',
            targetBalance: 800,
          },
        ],
      ]);
    });

    it('emits saved without a new balance when the field is left empty', async () => {
      const wrapper = mountModal({ account: ACCOUNT });

      await saveButton(wrapper).trigger('click');
      await flushPromises();

      expect(wrapper.emitted('saved')).toEqual([
        [{ name: 'Banco', initialBalance: 500, id: 'acc-1', sync_id: 'acc-1' }],
      ]);
    });
  });

  describe('modal actions', () => {
    it('emits dismiss when the close button is pressed', async () => {
      const wrapper = mountModal();

      await wrapper.find('ion-buttons ion-button').trigger('click');

      expect(wrapper.emitted('dismiss')).toHaveLength(1);
    });

    it('asks for confirmation before deleting the account', async () => {
      const wrapper = mountModal({ account: ACCOUNT });

      expect(wrapper.findAllComponents(IonAlert)[0].props('isOpen')).toBe(false);

      await wrapper.find('[data-cy="delete-account"]').trigger('click');

      expect(wrapper.findAllComponents(IonAlert)[0].props('isOpen')).toBe(true);
      expect(wrapper.emitted('delete')).toBeUndefined();
    });

    it('emits delete with the account id once the alert is confirmed', async () => {
      const wrapper = mountModal({ account: ACCOUNT });

      await wrapper.find('[data-cy="delete-account"]').trigger('click');

      const destructive = alertButtons(wrapper, 0).find((button) => button.role === 'destructive');
      expect(destructive, 'the alert must offer a destructive action').toBeTruthy();

      destructive!.handler!();

      expect(wrapper.emitted('delete')).toEqual([['acc-1']]);
    });

    it('opens the balance help popover', async () => {
      const wrapper = mountModal({ account: ACCOUNT });

      await wrapper.find('[data-cy="balance-help"]').trigger('click');

      const popover = wrapper.findAllComponents({ name: 'IonPopover' })[0];
      expect(popover.props('isOpen')).toBe(true);
    });
  });

  describe('account movements', () => {
    it('lists the movements of the account', () => {
      const wrapper = mountModal({ account: ACCOUNT, transactions: TRANSACTIONS });

      expect(wrapper.find('ion-badge').text()).toBe('2');
      expect(wrapper.findAll('.agenda-item')).toHaveLength(2);
      expect(movementRow(wrapper, 'Salario').text()).toContain('Salario');
      expect(movementRow(wrapper, 'Compra').text()).toContain('Compra');
    });

    it('lists the days by their newest movement and the movements of a day from the newest to the oldest', () => {
      const wrapper = mountModal({ account: ACCOUNT, transactions: ORDERED_TRANSACTIONS });

      const names = wrapper.findAll('.agenda-item').map((item) =>
        ORDERED_TRANSACTIONS.find((tx) => item.text().includes(tx.name))?.name,
      );

      expect(names).toEqual(['Ajuste', 'Compra', 'Bono', 'Salario']);
      expect(wrapper.findAll('.day-divider')).toHaveLength(3);
    });

    it('shows the accumulated balance of every movement and the total of every day', () => {
      const wrapper = mountModal({ account: ACCOUNT, transactions: ORDERED_TRANSACTIONS });

      // The balances are computed in chronological order (Salario, Bono, Compra,
      // Ajuste) and shown in the display order (Ajuste, Compra, Bono, Salario).
      const balances = wrapper
        .findAll('.agenda-item')
        .map((row) => row.find('.movement-end p').text().trim());

      expect(balances).toEqual([
        formatCurrency({ value: 1450 }),
        formatCurrency({ value: 1400 }),
        formatCurrency({ value: 1600 }),
        formatCurrency({ value: 1500 }),
      ]);

      const dayTotals = wrapper.findAll('.day-divider').map((divider) => {
        const labels = divider.findAll('ion-label');

        return labels[labels.length - 1].text().trim();
      });

      expect(dayTotals).toEqual([
        formatCurrency({ value: 50 }),
        formatCurrency({ value: -200 }),
        formatCurrency({ value: 1100 }),
      ]);
    });

    it('breaks the tie between two movements of the same day with their UUID ids', () => {
      // In production the id of a movement is the UUID of its `sync_id`, so a
      // tie-break that compares the ids numerically decides nothing and the
      // order falls back to the order the rows came in.
      const tied: TransactionRow[] = [
        {
          id: '6f1c2a54-0000-4000-8000-000000000001',
          date: '2026-01-10',
          type: 'ingreso',
          amount: 100,
          createdAt: 5,
          name: 'Primero',
        },
        {
          id: '6f1c2a54-0000-4000-8000-000000000002',
          date: '2026-01-10',
          type: 'ingreso',
          amount: 50,
          createdAt: 5,
          name: 'Segundo',
        },
      ];

      const wrapper = mountModal({ account: ACCOUNT, transactions: tied });

      const names = wrapper.findAll('.agenda-item').map((item) => item.text());
      expect(names[0]).toContain('Segundo');
      expect(names[1]).toContain('Primero');

      const balances = wrapper
        .findAll('.agenda-item')
        .map((row) => row.find('.movement-end p').text().trim());
      expect(balances).toEqual([formatCurrency({ value: 650 }), formatCurrency({ value: 600 })]);
    });

    it('shows the empty state when the account has no movements', () => {
      const wrapper = mountModal({ account: ACCOUNT });

      expect(wrapper.text()).toContain('No hay datos');
      expect(wrapper.findAll('.agenda-item')).toHaveLength(0);
    });

    it('removes a movement after the delete confirmation', async () => {
      const wrapper = mountModal({ account: ACCOUNT, transactions: TRANSACTIONS });

      const deleteButton = movementRow(wrapper, 'Salario')
        .find('.movement-actions')
        .findAll('ion-button')[1];
      await deleteButton.trigger('click');

      const confirm = alertButtons(wrapper, 1).find((button) => button.role !== 'cancel');
      expect(confirm, 'the confirmation must offer the delete action').toBeTruthy();

      confirm!.handler!();
      await flushPromises();

      expect(removeEntryMock).toHaveBeenCalledTimes(1);
      expect(removeEntryMock).toHaveBeenCalledWith({ id: 'tx-1' });
    });

    it('closes the modal and opens the movement editor', async () => {
      const wrapper = mountModal({ account: ACCOUNT, transactions: TRANSACTIONS });

      const editButton = movementRow(wrapper, 'Salario')
        .find('.movement-actions')
        .findAll('ion-button')[0];
      await editButton.trigger('click');
      await flushPromises();

      expect(wrapper.emitted('dismiss')).toHaveLength(1);
      expect(routerPush).toHaveBeenCalledWith('/budget/entry/edit?entryId=tx-1');
    });
  });
});
