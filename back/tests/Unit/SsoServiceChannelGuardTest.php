<?php

// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

namespace Tests\Unit;

use App\Providers\AppServiceProvider;
use PHPUnit\Framework\TestCase;

class SsoServiceChannelGuardTest extends TestCase
{
    public function test_it_fails_without_the_service_credential(): void
    {
        $this->expectException(\RuntimeException::class);

        AppServiceProvider::assertSsoServiceChannelConfigured('', 'onespend-app');
    }

    public function test_it_accepts_a_configured_service_credential(): void
    {
        $this->assertNull(AppServiceProvider::assertSsoServiceChannelConfigured('a-secret', 'onespend-app'));
    }
}
