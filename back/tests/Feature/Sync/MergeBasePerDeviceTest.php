<?php

// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

namespace Tests\Feature\Sync;

use App\Models\Account;
use App\Models\SyncMetadata;
use App\Models\User;
use App\Services\Sync\SyncOrchestratorService;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Tests\TestCase;

/**
 * GitHub #58: the merge base is stored per device.
 *
 * The merge base used to be shared by every device of the user, so a stale
 * device was compared against a base that described another device's change.
 * Its stale payload then looked like a plain update and silently reverted
 * the newer server value.
 *
 * With the base scoped to the device that pushed it, a device that never
 * synced the row has no base of its own: its push is reported as a
 * conflict instead of overwriting the server row.
 */
class MergeBasePerDeviceTest extends TestCase
{
    use RefreshDatabase;

    private SyncOrchestratorService $orchestrator;

    private User $user;

    protected function setUp(): void
    {
        parent::setUp();
        $this->orchestrator = app(SyncOrchestratorService::class);
        $this->user = User::factory()->create();
    }

    private function accountPayload(array $overrides = []): array
    {
        return array_merge([
            'id' => 'acc-device-1',
            'name' => 'Original',
            'initial_balance' => 100,
            'status' => 'active',
            'updated_at' => now()->timestamp,
        ], $overrides);
    }

    private function serverAccount(): Account
    {
        return Account::where('sync_id', 'acc-device-1')
            ->where('user_id', $this->user->id)
            ->firstOrFail();
    }

    public function test_a_stale_device_cannot_silently_revert_a_newer_change(): void
    {
        // Device A creates the account.
        $this->orchestrator->merge(
            ['account' => [$this->accountPayload()]],
            $this->user->id,
            'device-a'
        );

        // Device A changes the balance: the server row is now newer than
        // what any other device knows.
        $this->orchestrator->merge(
            ['account' => [$this->accountPayload(['initial_balance' => 150])]],
            $this->user->id,
            'device-a'
        );

        // Device B pushes a stale copy: it never saw the change of device A
        // and it carries the version it last knew (1).
        $result = $this->orchestrator->merge(
            ['account' => [$this->accountPayload([
                'name' => 'Renamed by B',
                'initial_balance' => 0,
                'version' => 1,
            ])]],
            $this->user->id,
            'device-b'
        );

        $this->assertArrayHasKey('account', $result['conflicts'] ?? [], 'The stale push must be reported as a conflict');
        $this->assertSame('concurrent_edit', $result['conflicts']['account'][0]['conflict_type']);
        $this->assertSame('acc-device-1', $result['conflicts']['account'][0]['sync_id']);
        $this->assertEmpty($result['updated'] ?? [], 'The stale push must not update the row');

        $account = $this->serverAccount();
        $this->assertSame(150.0, (float) $account->initial_balance, 'The stale device must not revert the newer balance');
        $this->assertSame('Original', $account->name, 'The stale device must not overwrite the server row');
    }

    public function test_the_merge_base_is_stored_per_device(): void
    {
        $this->orchestrator->merge(
            ['account' => [$this->accountPayload()]],
            $this->user->id,
            'device-a'
        );

        $baseA = SyncMetadata::where('entity_type', 'account')
            ->where('entity_id', 'acc-device-1')
            ->where('user_id', $this->user->id)
            ->where('device_id', 'device-a')
            ->first();

        $this->assertNotNull($baseA, 'Device A must have its own merge base');
        $base = $baseA->base_data;
        $this->assertSame(100.0, (float) $base['initial_balance']);
        $this->assertArrayHasKey('_version', $base);

        // Device B pushes the same row and gets its own base: the base of
        // device A is not replaced by it.
        $this->orchestrator->merge(
            ['account' => [$this->accountPayload(['version' => 1])]],
            $this->user->id,
            'device-b'
        );

        $baseB = SyncMetadata::where('entity_type', 'account')
            ->where('entity_id', 'acc-device-1')
            ->where('user_id', $this->user->id)
            ->where('device_id', 'device-b')
            ->first();

        $this->assertNotNull($baseB, 'Device B must have its own merge base');
        $this->assertNotSame($baseA->getKey(), $baseB->getKey(), 'Each device has its own base row');

        $baseA->refresh();
        $base = $baseA->base_data;
        $this->assertSame(100.0, (float) $base['initial_balance'], 'The base of device A must stay untouched');
    }

    public function test_a_device_does_not_conflict_with_its_own_pushes(): void
    {
        $created = $this->orchestrator->merge(
            ['account' => [$this->accountPayload()]],
            $this->user->id,
            'device-a'
        );

        $this->assertEmpty($created['conflicts'] ?? [], 'The create of a device must not conflict');
        $this->assertArrayHasKey('account', $created['created'] ?? []);

        $updated = $this->orchestrator->merge(
            ['account' => [$this->accountPayload(['initial_balance' => 250])]],
            $this->user->id,
            'device-a'
        );

        $this->assertEmpty($updated['conflicts'] ?? [], 'The update of a device must not conflict with itself');
        $this->assertArrayHasKey('account', $updated['updated'] ?? []);
        $this->assertSame(250.0, (float) $this->serverAccount()->initial_balance);
    }

    public function test_the_push_payload_carries_the_device_id_to_the_merge_base(): void
    {
        $response = $this->actingAs($this->user, 'web')
            ->postJson('/api/sync/merge', [
                'device_id' => 'device-http',
                'data' => [
                    'account' => [$this->accountPayload()],
                ],
            ]);

        $response->assertStatus(200);

        $meta = SyncMetadata::where('entity_type', 'account')
            ->where('entity_id', 'acc-device-1')
            ->where('user_id', $this->user->id)
            ->where('device_id', 'device-http')
            ->first();

        $this->assertNotNull($meta, 'The base of the pushing device must be stored under its device id');
        $base = $meta->base_data;
        $this->assertSame('Original', $base['name']);
        $this->assertArrayHasKey('_version', $base);
    }

    public function test_a_conflict_opened_before_the_device_id_existed_stays_actionable(): void
    {
        // A conflict left open by the version without device ids lives under
        // the legacy empty device id: the migration keeps it there.
        $this->orchestrator->merge(
            ['account' => [$this->accountPayload()]],
            $this->user->id,
            ''
        );

        $legacyMeta = SyncMetadata::where('entity_type', 'account')
            ->where('entity_id', 'acc-device-1')
            ->where('user_id', $this->user->id)
            ->where('device_id', '')
            ->firstOrFail();

        $legacyMeta->sync_status = 'conflict';
        $legacyMeta->conflict_data = ['initial_balance' => ['client' => 0, 'server' => 100]];
        $legacyMeta->save();

        // The upgraded app sends its own device id, so the legacy conflict
        // must still be listed.
        $listing = $this->actingAs($this->user, 'web')
            ->getJson('/api/sync/active-conflicts?device_id=device-new');

        $listing->assertStatus(200);
        $this->assertSame(
            ['acc-device-1'],
            array_column($listing->json('conflicts'), 'entity_id'),
            'The legacy conflict must stay visible to the upgraded device'
        );

        // And it must be resolvable: the row is adopted by the device.
        $resolution = $this->actingAs($this->user, 'web')
            ->postJson('/api/sync/resolve-conflict', [
                'entity_type' => 'account',
                'entity_id' => 'acc-device-1',
                'resolution' => 'server',
                'device_id' => 'device-new',
            ]);

        $resolution->assertStatus(200);

        $legacyMeta->refresh();
        $this->assertSame('resolved', $legacyMeta->sync_status, 'The legacy conflict must be closed');
        $this->assertSame('device-new', $legacyMeta->device_id, 'The legacy conflict must be adopted by the device');
    }

    public function test_a_push_without_device_id_keeps_working(): void
    {
        // A legacy client does not send the device id: the push still works
        // and its base lives under the empty device id.
        $response = $this->actingAs($this->user, 'web')
            ->postJson('/api/sync/merge', [
                'data' => [
                    'account' => [$this->accountPayload()],
                ],
            ]);

        $response->assertStatus(200);

        $meta = SyncMetadata::where('entity_type', 'account')
            ->where('entity_id', 'acc-device-1')
            ->where('user_id', $this->user->id)
            ->where('device_id', '')
            ->first();

        $this->assertNotNull($meta, 'A legacy push keeps its base under the empty device id');
    }
}
