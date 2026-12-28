<?php

// SPDX-FileCopyrightText: 2026 DowarDev
//
// SPDX-License-Identifier: AGPL-3.0-only

namespace Tests\Feature;

use Tests\TestCase;

class DependencyAuditContractTest extends TestCase
{
    /**
     * The first version that carries the upstream fixes of both advisories.
     *
     * PKSA-q5t3-8g8c-p7t9 (SMTP command injection through an unfolded CRLF in a
     * quoted local part) and PKSA-vkg8-98zx-4wms (quadratic CPU use on long
     * Unicode domain labels) reach every release of the package up to 4.0.5.
     *
     * The advisory database describes them as affecting the releases up to
     * 4.0.5, but the upstream fixes only land in 4.0.7. Between 4.0.6 and
     * 4.0.7 the parser changes (Comment, DomainLiteral, DomainPart and
     * DoubleQuote): 4.0.6 still accepts a quoted local part with an unfolded
     * CRLF and still lacks the length bail-outs of the domain parsing, so a
     * lockfile on 4.0.6 passes the audit and stays injectable.
     */
    private const FIRST_CLEARED_VERSION = '4.0.7';

    public function test_locked_email_validator_is_outside_the_advisory_range(): void
    {
        $locked = $this->lockedVersionOf('egulias/email-validator');

        $this->assertNotNull(
            $locked,
            'egulias/email-validator is not in the lockfile anymore'
        );
        $this->assertTrue(
            version_compare($locked, self::FIRST_CLEARED_VERSION, '>='),
            sprintf(
                'egulias/email-validator %s is inside the advisory range, it has to be %s or newer',
                $locked,
                self::FIRST_CLEARED_VERSION
            )
        );
    }

    private function lockedVersionOf(string $package): ?string
    {
        $lockfile = base_path('composer.lock');
        $this->assertFileExists($lockfile);

        $decoded = json_decode((string) file_get_contents($lockfile), true);
        $this->assertIsArray($decoded);

        foreach ($decoded['packages'] ?? [] as $locked) {
            if (($locked['name'] ?? null) === $package) {
                return $locked['version'] ?? null;
            }
        }

        return null;
    }
}
