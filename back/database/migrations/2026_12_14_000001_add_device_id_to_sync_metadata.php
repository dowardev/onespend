<?php

// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    public function up(): void
    {
        Schema::table('sync_metadata', function (Blueprint $table) {
            $table->string('device_id', 64)->default('')->after('user_id');
        });

        // The rows created before this migration belong to the shared base, which
        // is exactly the base an installation without a device id keeps using.
        DB::statement("UPDATE sync_metadata SET device_id = '' WHERE device_id IS NULL OR device_id = ''");

        Schema::table('sync_metadata', function (Blueprint $table) {
            $table->dropUnique('sync_metadata_unique_entity');
            $table->unique(
                ['entity_type', 'entity_id', 'user_id', 'device_id'],
                'sync_metadata_unique_entity_device'
            );
        });
    }

    public function down(): void
    {
        // The per-device rows have to go before the old unique constraint comes
        // back: restoring it first fails while several devices share an entity.
        DB::statement('DELETE FROM sync_metadata WHERE device_id <> \'\'');

        Schema::table('sync_metadata', function (Blueprint $table) {
            $table->dropUnique('sync_metadata_unique_entity_device');
            $table->unique(['entity_type', 'entity_id', 'user_id'], 'sync_metadata_unique_entity');
        });

        Schema::table('sync_metadata', function (Blueprint $table) {
            $table->dropColumn('device_id');
        });
    }
};
