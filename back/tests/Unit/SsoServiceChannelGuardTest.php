<?php

// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

namespace Tests\Unit;

use App\Providers\AppServiceProvider;
use Illuminate\Support\Facades\Log;
use Tests\TestCase;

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

    public function test_it_describes_the_missing_service_credential(): void
    {
        $error = AppServiceProvider::ssoServiceChannelConfigurationError(null, 'onespend-app');

        $this->assertIsString($error);
        $this->assertStringContainsString('SSO_CLIENT_SECRET', $error);
        $this->assertStringContainsString('onespend-app', $error);
    }

    public function test_it_reports_no_error_for_a_configured_service_credential(): void
    {
        $this->assertNull(AppServiceProvider::ssoServiceChannelConfigurationError('a-secret', 'onespend-app'));
    }

    public function test_the_boot_does_not_fail_without_the_service_credential(): void
    {
        config(['sso.client_secret' => null, 'sso.client_id' => 'onespend-app']);

        Log::spy();

        (new AppServiceProvider($this->app))->reportSsoServiceChannelConfiguration();
        (new AppServiceProvider($this->app))->boot();

        Log::shouldHaveReceived('critical')->once();
        $this->assertTrue(true);
    }

    public function test_the_health_endpoint_answers_without_the_service_credential(): void
    {
        config(['sso.client_secret' => null, 'sso.client_id' => 'onespend-app']);

        $this->get('/up')->assertOk();
    }
}
