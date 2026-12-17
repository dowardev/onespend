<!--
SPDX-FileCopyrightText: 2026 DowarDev

SPDX-License-Identifier: AGPL-3.0-only
-->

<template>
  <ion-card class="shadow1">
    <ion-item lines="full" class="transparent">
      <ion-input
        v-model="form.name"
        :label="t('suppliers.modals.supplierformcomponent.text')"
        label-placement="floating"
        required
      ></ion-input>
    </ion-item>
    <ion-note v-if="v$.name.$error" color="danger" class="validation-error">
      {{ t('suppliers.modals.supplierformcomponent.nameRequired') }}
    </ion-note>
  </ion-card>

  <ion-list v-if="!showNewProductFields" class="transparent suppliers__products-list">
    <ion-list-header>
      <ion-label>{{ t('suppliers.modals.supplierformcomponent.label') }}</ion-label>

      <ion-button :disabled="showProductSearch" expand="full" @click="toggleProductSearch">
        <ion-icon :icon="searchOutline" />
      </ion-button>

      <ion-button
        expand="full"
        :disabled="showNewProductFields"
        @click="showNewProductFields = true"
      >
        <ion-icon :icon="addOutline" />
      </ion-button>
    </ion-list-header>

    <div class="list-content suppliers__products-content" style="overflow-y: auto">
      <template v-if="showProductSearch">
        <ion-item
          lines="none"
          style="position: sticky; top: 0; background-color: white; z-index: 1000"
        >
          <ion-searchbar
            v-model="productSearchTerm"
            mode="ios"
            :placeholder="t('suppliers.modals.supplierformcomponent.placeholder')"
            show-clear-button="focus"
          ></ion-searchbar>

          <ion-button slot="end" fill="clear" @click="showProductSearch = false"
            >{{ t('common.cancel') }}</ion-button
          >
        </ion-item>
      </template>

      <template v-if="!showNewProductFields">
        <ion-item
          v-for="item in filteredProducts"
          :key="item.originalIndex"
          lines="full"
          class="transparent"
          button
          @click="editProduct({ idx: item.originalIndex })"
        >
          <template v-if="editingIndex !== item.originalIndex">
            <ion-thumbnail
              v-if="getProductImage(item.product)"
              slot="start"
              style="min-width: 48px; margin-right: 8px"
            >
              <img :src="getProductImage(item.product)" alt="product" />
            </ion-thumbnail>

            <ion-label>
              <h3>{{ item.product.name }}</h3>
              <p v-if="item.product.price">{{ t('suppliers.modals.supplierformcomponent.price', { price: item.product.price }) }}</p>
            </ion-label>

            <ion-buttons slot="end" class="supplier-actions">
              <ion-button
                fill="clear"
                color="danger"
                @click.stop="removeProduct({ idx: item.originalIndex })"
              >
                <ion-icon :icon="trashOutline" />
              </ion-button>
            </ion-buttons>
          </template>
        </ion-item>
      </template>
    </div>
  </ion-list>

  <ion-list v-if="showNewProductFields">
    <ion-list-header>
      <ion-label>{{ editingIndex !== null ? 'Editar producto' : 'Nuevo producto' }}</ion-label>

      <ion-buttons>
        <ion-button color="primary" @click="addProduct">
          <ion-icon :icon="saveOutline" />
        </ion-button>

        <ion-button color="warning" @click="cancelNewProduct">
          <ion-icon :icon="closeOutline" />
        </ion-button>
      </ion-buttons>
    </ion-list-header>

    <div class="list-content">
      <template v-if="showNewProductFields">
        <ion-item class="transparent">
          <ion-input
            v-model="newProduct.name"
            :label="t('suppliers.modals.supplierformcomponent.nameLabel')"
            label-placement="floating"
          ></ion-input>
        </ion-item>

        <ion-item class="transparent">
          <ion-input
            v-model.number="newProduct.price"
            :label="t('suppliers.modals.supplierformcomponent.priceLabel')"
            label-placement="floating"
            type="number"
          ></ion-input>
        </ion-item>

        <ion-item class="transparent" button @click="openFileDialog">
          <label class="file-input-label">
            <input
              ref="fileInput"
              type="file"
              accept="image/*"
              style="display: none"
              @change="onFileChange({ e: $event })"
            />
            Adjuntar imagen (opcional)
          </label>

          <ion-thumbnail v-if="newProduct.imageBase64" slot="end" style="margin-left: 12px">
            <img :src="newProduct.imageBase64" alt="preview" />
          </ion-thumbnail>

          <ion-button
            v-if="newProduct.imageBase64"
            slot="end"
            color="danger"
            fill="clear"
            @click.stop="removeImage"
          >
            <ion-icon :icon="trashOutline" />
          </ion-button>
        </ion-item>
      </template>
    </div>
  </ion-list>
</template>

<script setup lang="ts">
import {
  IonCard,
  IonInput,
  IonList,
  IonListHeader,
  IonLabel,
  IonItem,
  IonSearchbar,
  IonThumbnail,
  IonButtons,
  IonButton,
  IonIcon,
  IonNote,
  toastController,
} from '@ionic/vue';
import { useLocale } from '@/composables/useLocale';
import { mergeProductMetadata } from '@/utils/supplierProducts';
import { reactive, ref, computed, watch, onBeforeUnmount, toRaw } from 'vue';
import { addOutline, closeOutline, saveOutline, searchOutline, trashOutline } from 'ionicons/icons';
import { useVuelidate } from '@vuelidate/core';
import { required, maxLength } from '@vuelidate/validators';

import type { Supplier } from '@/controllers/suppliersController';
import { getToken } from '@/services/tokenStorage';
import { createDpopProofHeader, resolveSameOriginUrl } from '@/services/dpopProof';
import { resolveApiBaseUrl } from '@/services/sync/syncConfig';


const { t } = useLocale();
export interface SupplierFormProduct {
  name: string;
  price: number;
  imageBase64?: string | null;
  imageUrl?: string | null;
  // The identity of the stored product travels with the edit: without it the
  // sync id and the server metadata of that product are wiped from the
  // stored row when the supplier is saved.
  sync_id?: string;
  serverId?: number | null;
  supplierId?: string;
  status?: string;
}

export interface SupplierFormPayload {
  name: string;
  products: SupplierFormProduct[];
}

const props = defineProps<{
  supplier?: Supplier | null;
  submitTrigger?: number;
}>();

const emit = defineEmits<{
  (e: 'saved', payload: SupplierFormPayload): void;
  (e: 'dismiss'): void;
}>();

type Product = SupplierFormProduct;

const form = reactive({ name: '', products: [] as Product[] });
const rules = computed(() => ({
  name: { required, maxLength: maxLength(255) },
}));
const v$ = useVuelidate(rules, form);
const newProduct = reactive({
  name: '',
  price: 0,
  imageBase64: null as string | null,
});
const showNewProductFields = ref(true);
const editingIndex = ref<number | null>(null);
const productSearchTerm = ref('');
const showProductSearch = ref(false);
const fileInput = ref<HTMLInputElement | null>(null);

async function presentToast(params: {
  message: string;
  duration: number;
  color: string;
  position: 'bottom' | 'top' | 'middle';
}) {
  const toast = await toastController.create(params);
  await toast.present();
}

async function compressImage(file: File, quality = 0.6): Promise<string> {
  return await new Promise((resolve, reject) => {
    const img = new Image();
    const blobUrl = URL.createObjectURL(file);
    img.onload = () => {
      URL.revokeObjectURL(blobUrl);
      const canvas = document.createElement('canvas');
      const ctx = canvas.getContext('2d')!;
      const maxSize = 1024;
      let { width, height } = img;
      if (width > height && width > maxSize) {
        height = (height * maxSize) / width;
        width = maxSize;
      } else if (height > maxSize) {
        width = (width * maxSize) / height;
        height = maxSize;
      }
      canvas.width = width;
      canvas.height = height;
      ctx.drawImage(img, 0, 0, width, height);
      resolve(canvas.toDataURL('image/jpeg', quality));
    };
    img.onerror = () => {
      URL.revokeObjectURL(blobUrl);
      reject(new Error('Failed to compress image'));
    };
    img.src = blobUrl;
  });
}

async function fileToBase64(file: File): Promise<string> {
  if (file.type.startsWith('image/')) {
    try {
      return await compressImage(file, 0.6);
    } catch (err) {
      console.warn('Image compression failed, using original:', err);
      return await new Promise((resolve, reject) => {
        const reader = new FileReader();
        reader.onload = () => resolve(String(reader.result));
        reader.onerror = () => reject(new Error('Failed to read file'));
        reader.readAsDataURL(file);
      });
    }
  }
  return await new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(String(reader.result));
    reader.onerror = () => reject(new Error('Failed to read file'));
    reader.readAsDataURL(file);
  });
}

function openFileDialog() {
  fileInput.value?.click();
}

async function onFileChange(params: { e: Event }) {
  const { e } = params;
  const el = e.target as HTMLInputElement;
  if (!el || !el.files || !el.files.length) return;
  const f = el.files[0];
  try {
    newProduct.imageBase64 = await fileToBase64(f);
  } catch (err) {
    console.error('Failed to read image', err);
  }
  if (el) el.value = '';
}

function removeImage() {
  newProduct.imageBase64 = null;
  if (fileInput.value) fileInput.value.value = '';
}

const loadedImages = reactive(new Map<string, string>());

async function fetchProductImage(params: { imageUrl: string }): Promise<void> {
  const { imageUrl } = params;
  if (loadedImages.has(imageUrl)) return;
  try {
    const token = await getToken();
    const headers: Record<string, string> = { Authorization: `Bearer ${token}` };
    // GitHub #47: the product image is served by our own API, so the
    // request carries the DPoP proof too. A URL that points somewhere else
    // is not signed: the proof would be useless there and it would send a
    // hash of the token to a third party.
    const apiBaseUrl = await resolveApiBaseUrl();
    // The image URL can arrive as a root relative path, so it is resolved
    // against the API base before the origin is compared and before it is
    // signed and fetched.
    const resolved = resolveSameOriginUrl({ url: imageUrl, base: apiBaseUrl });
    if (resolved.isSameOrigin) {
      const dpopProof = await createDpopProofHeader({ method: 'GET', url: resolved.url, accessToken: token });
      if (dpopProof) headers['DPoP'] = dpopProof;
    }
    const response = await fetch(resolved.url, {
      headers,
    });
    if (!response.ok) return;
    const blob = await response.blob();
    loadedImages.set(imageUrl, URL.createObjectURL(blob));
  } catch {
    // Image unavailable, skip
  }
}

function getProductImage(product: Product): string | null {
  return product.imageBase64 || loadedImages.get(product.imageUrl ?? '') || null;
}

onBeforeUnmount(() => {
  loadedImages.forEach((blobUrl) => {
    URL.revokeObjectURL(blobUrl);
  });
  loadedImages.clear();
});

function loadProductImages(products: Product[]): void {
  for (const product of products) {
    if (!product.imageBase64 && product.imageUrl) {
      fetchProductImage({ imageUrl: product.imageUrl });
    }
  }
}

watch(
  () => props.supplier,
  (s) => {
    if (s) {
      form.name = s.name || '';
      form.products = s.products
        ? structuredClone(toRaw(s.products))
        : [];
      loadProductImages(form.products);
      showNewProductFields.value = !form.products || form.products.length === 0;
    } else {
      form.name = '';
      form.products = [];
      showNewProductFields.value = true;
    }
    editingIndex.value = null;
    newProduct.name = '';
    newProduct.price = 0;
    productSearchTerm.value = '';
    showProductSearch.value = false;
  },
  { immediate: true },
);

watch(
  () => props.submitTrigger,
  (val, oldVal) => {
    console.log('[SupplierFormComponent] submitTrigger changed', { val, oldVal });
    if (val !== undefined && val !== oldVal) {
      onSubmit();
    }
  },
);

const filteredProducts = computed(() => {
  const term = (productSearchTerm.value || '').toString().toLowerCase().trim();
  const products = (form.products || []) as Product[];
  const mapped = products.map((p, idx) => ({ product: p, originalIndex: idx }));
  if (!term) return mapped;
  return mapped.filter((item) => {
    const name = (item.product.name || '').toString().toLowerCase();
    const price = item.product.price != null ? String(item.product.price) : '';
    return name.includes(term) || price.includes(term);
  });
});

function toggleProductSearch() {
  showProductSearch.value = !showProductSearch.value;
  if (!showProductSearch.value) productSearchTerm.value = '';
}

function addProduct() {
  // The product name/price inputs are bound with `v-model`, so the reactive
  // model is the source of truth. A DOM query keyed on the translated
  // placeholder text would break on any translation change (and matched
  // nothing at all, because those inputs carry a label, not a placeholder).
  const productName = (newProduct.name || '').trim();
  const productPrice = Number(newProduct.price);

  if (!productName) return;

  const productData = {
    name: productName,
    price: isNaN(productPrice) ? 0 : productPrice,
    imageBase64: newProduct.imageBase64 || null,
  };

  if (editingIndex.value != null && form.products[editingIndex.value]) {
    // The edited product keeps its identity: the new object only carries the
    // name, the price and the image, so a plain replacement would wipe the
    // sync id and the server metadata of that product from the stored row.
    const existing = form.products[editingIndex.value];
    const edited = mergeProductMetadata({ base: existing, next: productData });

    form.products.splice(editingIndex.value, 1, edited);
  } else {
    form.products.push(productData);
  }

  editingIndex.value = null;
  // The inputs are bound with `v-model`, so resetting the model already
  // clears them (same as `cancelNewProduct` does).
  newProduct.name = '';
  newProduct.price = 0;
  showNewProductFields.value = false;
}

function cancelNewProduct() {
  showNewProductFields.value = false;
  newProduct.name = '';
  newProduct.price = 0;
  editingIndex.value = null;
}

function removeProduct(params: { idx: number }) {
  const { idx } = params;
  form.products.splice(idx, 1);
  if (editingIndex.value === idx) {
    editingIndex.value = null;
    newProduct.name = '';
    newProduct.price = 0;
    showNewProductFields.value = false;
  }
}

function editProduct(params: { idx: number }) {
  const { idx } = params;
  const p = form.products[idx];
  if (!p) return;
  editingIndex.value = idx;
  newProduct.name = p.name || '';
  newProduct.price = Number(p.price) || 0;
  showNewProductFields.value = true;
}

function onSubmit() {
  console.log('[SupplierFormComponent] onSubmit called', { name: form.name, productsCount: form.products?.length });
  v$.value.$touch();
  if (v$.value.$invalid) return;
  if (!form.products || form.products.length === 0) {
    showNewProductFields.value = true;
    presentToast({
      message: t('suppliers.modals.supplierformcomponent.message'),
      duration: 2000,
      color: 'warning',
      position: 'bottom',
    });
    return;
  }
  const payload: SupplierFormPayload = {
    name: form.name,
    products: form.products,
  };
  if (props.supplier?.id != null) (payload as any).id = props.supplier.id;
  if (props.supplier?.sync_id) (payload as any).sync_id = props.supplier.sync_id;
  console.log('[SupplierFormComponent] emitting saved', payload);
  emit('saved', payload);
}

function onCancel() {
  emit('dismiss');
}

defineExpose({ submit: onSubmit, cancel: onCancel });
</script>

<style scoped>
.suppliers__products-list {
  height: calc(100% - 102px);
}

.suppliers__products-content {
  height: calc(100% - 47px);
}

.supplier-actions {
  opacity: 0;
  pointer-events: none;
  transition: opacity 150ms ease;
}

ion-item:hover .supplier-actions,
ion-item:focus-within .supplier-actions {
  opacity: 1;
  pointer-events: auto;
}

@media (pointer: fine) {
  ion-item:hover .supplier-actions,
  ion-item:focus-within .supplier-actions {
    opacity: 1;
    pointer-events: auto;
  }
}

@media (pointer: coarse) {
  .supplier-actions {
    opacity: 1;
    pointer-events: auto;
  }
}

</style>
