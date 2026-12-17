<?php

// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

namespace Tests\Unit;

use App\Http\Middleware\ResolveSsoUser;
use Dowardev\SsoServer\Client\SsoServerClient;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Schema;
use Mockery;
use Tests\TestCase;

class ResolveSsoUserMiddlewareTest extends TestCase
{
    /**
     * Whether this test had to create the `users` table.
     *
     * The middleware resolves the user from the database, so the table has to
     * exist. The CI runs the suite over an empty database without migrations,
     * so the table is created here when it is missing and dropped afterwards.
     */
    private bool $createdUsersTable = false;

    protected function setUp(): void
    {
        parent::setUp();

        if (! Schema::hasTable('users')) {
            Schema::create('users', function (Blueprint $table): void {
                $table->id();
                $table->string('name')->nullable();
                $table->string('user')->nullable();
                $table->string('email')->nullable();
                $table->string('password')->nullable();
                $table->timestamps();
            });

            $this->createdUsersTable = true;
        }
    }

    protected function tearDown(): void
    {
        if ($this->createdUsersTable) {
            Schema::drop('users');
        }

        parent::tearDown();
    }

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
