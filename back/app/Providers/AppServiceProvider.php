<?php

// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

namespace App\Providers;

use App\Metrics\SyncMetrics;
use Illuminate\Auth\Notifications\ResetPassword;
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
        $this->guardSsoServiceChannel();

        ResetPassword::createUrlUsing(function (object $notifiable, string $token) {
            return config('app.frontend_url')."/password-reset/$token?email={$notifiable->getEmailForPasswordReset()}";
        });
    }

    /**
     * The SSO service channel is mandatory since sso-server 0.2, so the
     * credential is required before the application serves traffic.
     */
    private function guardSsoServiceChannel(): void
    {
        if ($this->app->runningInConsole() || in_array(app()->environment(), ['local', 'testing'], true)) {
            return;
        }

        self::assertSsoServiceChannelConfigured(config('sso.client_secret'), config('sso.client_id'));
    }

    public static function assertSsoServiceChannelConfigured(mixed $secret, mixed $clientId): void
    {
        if (! is_string($secret) || trim($secret) === '') {
            throw new RuntimeException(
                'The SSO service channel is not configured: set SSO_CLIENT_SECRET for the SSO client "'
                .(string) $clientId.'" and allow the client_credentials grant for it in the SSO.'
            );
        }
    }
}
