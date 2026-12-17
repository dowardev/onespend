<?php

// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

namespace App\Http\Middleware;

use App\Models\User;
use App\Providers\AppServiceProvider;
use Closure;
use Dowardev\SsoServer\Client\SsoServerClient;
use Illuminate\Http\Request;
use Symfony\Component\HttpFoundation\Response;

class ResolveSsoUser
{
    public function __construct(
        private readonly SsoServerClient $ssoClient,
    ) {}

    public function handle(Request $request, Closure $next): Response
    {
        $ssoUserId = $request->get('sso_user_id');

        if (! $ssoUserId) {
            return response()->json(['message' => 'No autenticado'], 401);
        }

        $user = User::find($ssoUserId);

        if (! $user) {
            $configurationError = AppServiceProvider::ssoServiceChannelConfigurationError(
                config('sso.client_secret'),
                config('sso.client_id'),
            );

            if ($configurationError !== null) {
                return response()->json(['message' => $configurationError], 503);
            }

            $ssoUser = $this->ssoClient->getUser();

            if ($ssoUser) {
                $user = User::updateOrCreate(
                    ['email' => $ssoUser->email],
                    [
                        'name' => $ssoUser->name ?? '',
                        'user' => $ssoUser->userName ?? '',
                        'email' => $ssoUser->email ?? '',
                        'password' => '',
                    ],
                );
            }
        }

        if (! $user) {
            return response()->json(['message' => 'Usuario no encontrado'], 404);
        }

        $request->setUserResolver(function () use ($user) {
            return $user;
        });

        return $next($request);
    }
}
