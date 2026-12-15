<?php

// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    /**
     * GitHub #58: an async merge runs later in a queued job, so the device the
     * push came from has to travel with the job. Without it the job would
     * write the merge base of the shared legacy row instead of the base of
     * the device that pushed.
     */
    public function up(): void
    {
        if (! Schema::hasColumn('merge_jobs', 'device_id')) {
            Schema::table('merge_jobs', function (Blueprint $table) {
                $table->string('device_id', 64)->default('')->after('user_id');
            });
        }
    }

    public function down(): void
    {
        if (Schema::hasColumn('merge_jobs', 'device_id')) {
            Schema::table('merge_jobs', function (Blueprint $table) {
                $table->dropColumn('device_id');
            });
        }
    }
};
