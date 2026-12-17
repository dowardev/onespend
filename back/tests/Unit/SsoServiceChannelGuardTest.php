<?php

// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

namespace Tests\Unit;

use App\Providers\AppServiceProvider;
use Illuminate\Cache\ArrayStore;
use Illuminate\Cache\Repository;
use Illuminate\Foundation\Application;
use Illuminate\Support\Facades\Cache;
use Illuminate\Support\Facades\Log;
use Tests\TestCase;

class SsoServiceChannelGuardTest extends TestCase
{
    public function test_it_describes_the_missing_service_credential(): void
    {
        $error = AppServiceProvider::ssoServiceChannelConfigurationError(null, 'onespend-app');

        $this->assertIsString($error);
        $this->assertStringContainsString('SSO_CLIENT_SECRET', $error);
        $this->assertStringContainsString('onespend-app', $error);
    }

    public function test_it_describes_the_missing_client_id(): void
    {
        $error = AppServiceProvider::ssoServiceChannelConfigurationError('a-secret', '  ');

        $this->assertIsString($error);
        $this->assertStringContainsString('SSO_CLIENT_ID', $error);
        $this->assertStringContainsString('SSO_CLIENT_SECRET', $error);
    }

    public function test_it_reports_no_error_for_a_configured_service_credential(): void
    {
        $this->assertNull(AppServiceProvider::ssoServiceChannelConfigurationError('a-secret', 'onespend-app'));
    }

    public function test_the_boot_reports_the_missing_credential_on_a_deployed_request(): void
    {
        config(['sso.client_secret' => null, 'sso.client_id' => 'onespend-app']);

        $this->useInMemoryCache();
        Log::spy();

        $this->bootAsDeployedRequest();

        Log::shouldHaveReceived('critical')->once();
    }

    public function test_the_boot_reports_the_missing_credential_only_once_per_hour(): void
    {
        config(['sso.client_secret' => null, 'sso.client_id' => 'onespend-app']);

        $this->useInMemoryCache();
        Log::spy();

        $this->bootAsDeployedRequest();
        $this->bootAsDeployedRequest();

        Log::shouldHaveReceived('critical')->once();
    }

    public function test_the_boot_reports_the_missing_credential_even_without_the_cache(): void
    {
        config(['sso.client_secret' => null, 'sso.client_id' => 'onespend-app']);

        Cache::spy();
        Cache::shouldReceive('has')->andThrow(new \RuntimeException('The cache is not available.'));
        Log::spy();

        $this->bootAsDeployedRequest();

        Log::shouldHaveReceived('critical')->once();
    }

    public function test_the_boot_stays_silent_while_running_in_the_console(): void
    {
        config(['sso.client_secret' => null, 'sso.client_id' => 'onespend-app']);

        $this->useInMemoryCache();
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
     * Replaces the cache with an in-memory one, so the rate limiter of the
     * configuration report is exercised without touching the real store.
     */
    private function useInMemoryCache(): void
    {
        Cache::swap(new Repository(new ArrayStore));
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
