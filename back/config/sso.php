<?php

// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

return [
    'sso_url' => env('SSO_URL', 'http://localhost:8001/api'),

    'jwt_issuer' => env('SSO_JWT_ISSUER', 'http://localhost:8001'),

    'jwks_cache_ttl' => (int) env('JWKS_CACHE_TTL', 3600),

    'roles_cache_ttl' => 300,

    'dpop_replay_ttl' => 120,

    'dpop_iat_leeway' => 60,

    // The client this backend identifies as against the SSO. It is also the
    // client of the service channel used to resolve roles (see
    // `client_secret` below), so its registration in the SSO has to allow
    // the `client_credentials` grant.
    //
    // The default is the OneSpend client registered in the SSO. Deployments
    // that leave SSO_CLIENT_ID unset used to run as the client "1"; they have
    // to set SSO_CLIENT_ID explicitly to the client of their own
    // registration, together with its secret, because that registration is
    // the one that has to allow the `client_credentials` grant.
    'client_id' => env('SSO_CLIENT_ID', 'onespend-app'),

    // The service credential of this backend. Role resolution runs over the
    // service channel (`client_credentials` against the SSO) instead of
    // forwarding the user's DPoP-bound token to `/me`, which no server can
    // satisfy: the DPoP private key only exists in the browser. The
    // channel is mandatory, so a missing secret fails every role
    // resolution with a configuration error (GitHub #47).
    'client_secret' => env('SSO_CLIENT_SECRET'),

    'role_mappings' => [
        'admin' => ['slug' => 'admin'],
    ],
];
