<?php

// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

namespace Tests\Unit;

use Dowardev\SsoServer\Auth\SsoServiceTokenProvider;
use Dowardev\SsoServer\Auth\SsoUserResolver;
use Dowardev\SsoServer\Exceptions\SsoConfigurationException;
use Dowardev\SsoServer\Http\SsoHttpClient;
use Dowardev\SsoServer\Types\SsoConfig;
use Illuminate\Http\Client\Request;
use Illuminate\Support\Facades\Http;
use Tests\TestCase;

/**
 * The contract of the SSO service channel.
 *
 * The backend resolves the roles of a user over the service channel
 * (`client_credentials` against the SSO) instead of forwarding the user's
 * DPoP-bound token to `/me`: a DPoP-bound token can never be replayed from a
 * server, because the proof needs the browser-held key. That resolution lives
 * in `dowardev/sso-server`, so the installed version of the package is what
 * decides whether the backend can authenticate at all (GitHub #47).
 *
 * The tests below pin that contract: they fail with a package version that
 * resolves the roles over `/me`, and they fail with a version that has no
 * service channel at all.
 */
class SsoServiceChannelTest extends TestCase
{
    private const SSO_URL = 'https://sso.test/api';

    protected function setUp(): void
    {
        parent::setUp();

        config([
            'sso.sso_url' => self::SSO_URL,
            'sso.jwt_issuer' => 'https://sso.test',
            'sso.client_id' => 'onespend-app',
            'sso.client_secret' => 'service-secret',
            'sso.roles_cache_ttl' => 300,
        ]);
    }

    /**
     * The installed package has to provide the service channel.
     *
     * `dowardev/sso-server` 0.2.x resolves the roles over `/me` with the
     * user's token and has no service channel at all, so the backend behind
     * it answers `500 sso_resolve_failed` for every authenticated request.
     */
    public function test_the_installed_package_provides_the_service_channel(): void
    {
        $this->assertTrue(
            class_exists(SsoServiceTokenProvider::class),
            'The installed dowardev/sso-server has to provide the service channel '
            .'(Dowardev\SsoServer\Auth\SsoServiceTokenProvider). The version that resolves '
            .'the roles over the user token cannot authenticate the backend (GitHub #47).',
        );
    }

    /**
     * The roles are resolved with the service token, never with the user's.
     */
    public function test_the_roles_are_resolved_over_the_service_channel(): void
    {
        Http::fake([
            self::SSO_URL.'/oauth/token' => Http::response([
                'token' => 'service-token',
                'expires_in' => 3600,
            ]),
            self::SSO_URL.'/users/42/roles' => Http::response([
                'roles' => ['admin'],
            ]),
        ]);

        $config = SsoConfig::fromConfig();
        $resolver = new SsoUserResolver($config, new SsoHttpClient($config));

        $roles = $resolver->resolve('42', 'the-dpop-bound-user-token');

        $this->assertSame(['admin'], $roles);

        Http::assertSent(function (Request $request): bool {
            return str_ends_with($request->url(), '/oauth/token')
                && ($request->data()['grant_type'] ?? null) === 'client_credentials'
                && ($request->data()['client_id'] ?? null) === 'onespend-app';
        });

        Http::assertSent(function (Request $request): bool {
            return str_ends_with($request->url(), '/users/42/roles')
                && ($request->header('Authorization')[0] ?? null) === 'Bearer service-token';
        });
    }

    /**
     * The user token is never forwarded to the SSO.
     *
     * That is the defect of the versions that resolve the roles over `/me`:
     * the SSO rejects the DPoP-bound token, so the request fails with
     * `dpop.incomplete_jwk`.
     */
    public function test_the_user_token_is_never_forwarded_to_the_sso(): void
    {
        Http::fake([
            self::SSO_URL.'/oauth/token' => Http::response([
                'token' => 'service-token',
                'expires_in' => 3600,
            ]),
            self::SSO_URL.'/users/42/roles' => Http::response([
                'roles' => ['admin'],
            ]),
        ]);

        $config = SsoConfig::fromConfig();
        $resolver = new SsoUserResolver($config, new SsoHttpClient($config));

        $resolver->resolve('42', 'the-dpop-bound-user-token');

        Http::assertNotSent(function (Request $request): bool {
            return str_contains($request->url(), '/me');
        });

        Http::assertNotSent(function (Request $request): bool {
            return in_array('the-dpop-bound-user-token', $request->header('Authorization'), true);
        });
    }

    /**
     * A missing service credential fails before any request.
     */
    public function test_a_missing_service_credential_fails_before_any_request(): void
    {
        Http::fake();

        $config = new SsoConfig(
            ssoUrl: self::SSO_URL,
            jwtIssuer: 'https://sso.test',
            clientId: 'onespend-app',
        );
        $resolver = new SsoUserResolver($config, new SsoHttpClient($config));

        $this->expectException(SsoConfigurationException::class);

        try {
            $resolver->resolve('42', 'the-dpop-bound-user-token');
        } finally {
            Http::assertNothingSent();
        }
    }
}
