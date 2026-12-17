<?php

// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

namespace Tests\Unit;

use App\Http\Middleware\ResolveSsoUser;
use Dowardev\SsoServer\Client\SsoServerClient;
use Illuminate\Http\Request;
use Mockery;
use Tests\TestCase;

class ResolveSsoUserMiddlewareTest extends TestCase
{
    public function test_it_answers_503_when_the_service_credential_is_missing(): void
    {
        config(['sso.client_secret' => null, 'sso.client_id' => 'onespend-app']);

        $ssoClient = Mockery::mock(SsoServerClient::class);
        $ssoClient->shouldNotReceive('getUser');

        $response = (new ResolveSsoUser($ssoClient))->handle(
            $this->requestForUnresolvedUser(),
            fn () => response('next'),
        );

        $this->assertSame(503, $response->getStatusCode());
        $this->assertStringContainsString('SSO_CLIENT_SECRET', $response->getContent());
    }

    public function test_it_answers_503_when_the_client_id_is_missing(): void
    {
        config(['sso.client_secret' => 'a-secret', 'sso.client_id' => null]);

        $ssoClient = Mockery::mock(SsoServerClient::class);
        $ssoClient->shouldNotReceive('getUser');

        $response = (new ResolveSsoUser($ssoClient))->handle(
            $this->requestForUnresolvedUser(),
            fn () => response('next'),
        );

        $this->assertSame(503, $response->getStatusCode());
        $this->assertStringContainsString('SSO_CLIENT_ID', $response->getContent());
    }

    public function test_it_resolves_the_user_through_the_sso_client_when_the_credential_is_configured(): void
    {
        config(['sso.client_secret' => 'a-secret', 'sso.client_id' => 'onespend-app']);

        $ssoClient = Mockery::mock(SsoServerClient::class);
        $ssoClient->shouldReceive('getUser')->once()->andReturn(null);

        $response = (new ResolveSsoUser($ssoClient))->handle(
            $this->requestForUnresolvedUser(),
            fn () => response('next'),
        );

        $this->assertSame(404, $response->getStatusCode());
        $this->assertStringContainsString('Usuario no encontrado', $response->getContent());
    }

    private function requestForUnresolvedUser(): Request
    {
        $request = Request::create('/api/budget-entries', 'GET');
        $request->merge(['sso_user_id' => 987654321]);

        return $request;
    }
}
