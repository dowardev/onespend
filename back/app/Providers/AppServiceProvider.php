<?php

// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

namespace App\Providers;

use App\Metrics\SyncMetrics;
use Illuminate\Auth\Notifications\ResetPassword;
use Illuminate\Support\Facades\Cache;
use Illuminate\Support\Facades\Log;
use Illuminate\Support\ServiceProvider;

class AppServiceProvider extends ServiceProvider
{
    /**
     * Rate limiter for the configuration fault report.
     */
    private const CONFIGURATION_FAULT_CACHE_KEY = 'sso-service-channel-configuration-reported';

    /**
     * Register any application services.
     */
    public function register(): void
    {
        $this->app->singleton(SyncMetrics::class, function () {
            return new SyncMetrics;
        });
    }

    /**
     * Bootstrap any application services.
     */
    public function boot(): void
    {
        if (! $this->app->runningInConsole() && ! in_array(app()->environment(), ['local', 'testing'], true)) {
            $this->reportSsoServiceChannelConfiguration();
        }

        ResetPassword::createUrlUsing(function (object $notifiable, string $token) {
            return config('app.frontend_url')."/password-reset/$token?email={$notifiable->getEmailForPasswordReset()}";
        });
    }

    /**
     * The SSO service channel is mandatory since sso-server 0.2, but a missing
     * credential must not take the whole backend down: the misconfiguration is
     * reported at boot and only the requests that resolve SSO users fail.
     *
     * The report is rate limited: the provider boots on every request, so an
     * unrepeated critical entry would write one line per request and exhaust
     * the log storage of a long running deployment.
     */
    public function reportSsoServiceChannelConfiguration(): void
    {
        $error = self::ssoServiceChannelConfigurationError(config('sso.client_secret'), config('sso.client_id'));

        if ($error === null) {
            return;
        }

        if (! self::ssoConfigurationFaultAlreadyReported()) {
            Log::critical($error);
        }
    }

    /**
     * Describes the SSO service channel fault, or null when it is configured.
     *
     * Both the client and its secret are required: a missing client id would
     * send the service channel as another client of the SSO, and the
     * misconfiguration has to name the client that is in use.
     */
    public static function ssoServiceChannelConfigurationError(mixed $secret, mixed $clientId): ?string
    {
        if (! is_string($clientId) || trim($clientId) === '') {
            return 'The SSO service channel is not configured: set SSO_CLIENT_ID to the client registered in the '
                .'SSO, together with SSO_CLIENT_SECRET, and allow the client_credentials grant for it.';
        }

        if (! is_string($secret) || trim($secret) === '') {
            return 'The SSO service channel is not configured: set SSO_CLIENT_SECRET for the SSO client "'
                .trim($clientId).'" and allow the client_credentials grant for it in the SSO.';
        }

        return null;
    }

    /**
     * Tells whether the configuration fault was already reported recently.
     *
     * The cache is only a rate limiter: when it is unavailable the fault is
     * reported again, because losing the report is worse than writing one
     * more line.
     */
    private static function ssoConfigurationFaultAlreadyReported(): bool
    {
        try {
            if (Cache::has(self::CONFIGURATION_FAULT_CACHE_KEY)) {
                return true;
            }

            Cache::put(self::CONFIGURATION_FAULT_CACHE_KEY, true, now()->addHour());
        } catch (\Throwable) {
            return false;
        }

        return false;
    }
}
