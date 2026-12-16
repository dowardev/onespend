<?php

// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

namespace App\Providers;

use App\Metrics\SyncMetrics;
use Illuminate\Auth\Notifications\ResetPassword;
use Illuminate\Support\Facades\Log;
use Illuminate\Support\ServiceProvider;
use RuntimeException;

class AppServiceProvider extends ServiceProvider
{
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
     */
    public function reportSsoServiceChannelConfiguration(): void
    {
        $error = self::ssoServiceChannelConfigurationError(config('sso.client_secret'), config('sso.client_id'));

        if ($error !== null) {
            Log::critical($error);
        }
    }

    /**
     * Describes the SSO service channel fault, or null when it is configured.
     */
    public static function ssoServiceChannelConfigurationError(mixed $secret, mixed $clientId): ?string
    {
        if (! is_string($secret) || trim($secret) === '') {
            return 'The SSO service channel is not configured: set SSO_CLIENT_SECRET for the SSO client "'
                .(string) $clientId.'" and allow the client_credentials grant for it in the SSO.';
        }

        return null;
    }

    public static function assertSsoServiceChannelConfigured(mixed $secret, mixed $clientId): void
    {
        $error = self::ssoServiceChannelConfigurationError($secret, $clientId);

        if ($error !== null) {
            throw new RuntimeException($error);
        }
    }
}
