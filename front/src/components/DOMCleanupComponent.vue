<!--
SPDX-FileCopyrightText: 2026 DowarDev

SPDX-License-Identifier: AGPL-3.0-only
-->

<template>
  <!-- This component is invisible and handles DOM cleanup -->
  <div class="dom-cleanup-component" aria-hidden="true" />
</template>

<script setup lang="ts">
import { onMounted, onUnmounted } from 'vue';
import { removeTemporaryElements } from '@/utils/domCleanup';

// Cleanup interval to periodically check for orphaned elements
let cleanupInterval: ReturnType<typeof setInterval>;

onMounted(() => {
  // Initial cleanup
  removeTemporaryElements();

  // Set up periodic cleanup (every 5 seconds)
  cleanupInterval = setInterval(() => {
    removeTemporaryElements();

  }, 5000);
});

onUnmounted(() => {
  if (cleanupInterval) {
    clearInterval(cleanupInterval);
  }

  // Final cleanup
  removeTemporaryElements();
});
</script>
