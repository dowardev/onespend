<?php

// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

namespace Tests\Unit;

use App\Providers\AppServiceProvider;
use Illuminate\Foundation\Application;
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

    public function test_the_boot_reports_the_missing_credential_on_a_deployed_request(): void
    {
        config(['sso.client_secret' => null, 'sso.client_id' => 'onespend-app']);

        Log::spy();

        $this->bootAsDeployedRequest();

        Log::shouldHaveReceived('critical')->once();
    }

    public function test_the_boot_stays_silent_while_running_in_the_console(): void
    {
        config(['sso.client_secret' => null, 'sso.client_id' => 'onespend-app']);

        Log::spy();

        (new AppServiceProvider($this->app))->boot();

        Log::shouldNotHaveReceived('critical');
    }

    public function test_the_health_endpoint_answers_without_the_service_credential(): void
    {
        config(['sso.client_secret' => null, 'sso.client_id' => 'onespend-app']);

        $this->get('/up')->assertOk();
    }

    /**
     * Boots the provider the way a deployed request does: not running in the
     * console and outside the local and testing environments.
     */
    private function bootAsDeployedRequest(): void
    {
        $runningInConsole = new \ReflectionProperty(Application::class, 'isRunningInConsole');
        $previousConsoleFlag = $runningInConsole->getValue($this->app);
        $previousEnvironment = $this->app['env'];

        $runningInConsole->setValue($this->app, false);
        $this->app['env'] = 'production';

        try {
            (new AppServiceProvider($this->app))->boot();
        } finally {
            $runningInConsole->setValue($this->app, $previousConsoleFlag);
            $this->app['env'] = $previousEnvironment;
        }
    }
}
