#!/usr/bin/env bash
# Verifies that the deploy key is accepted by the server before anything is built.
#
# The failure message must say which side is wrong: a rejected key, a stale host
# key and an unreachable host need three different fixes, and a flaky network
# must not fail a release.
#
# Environment:
#   DEPLOY_KEY            optional private key content. When set it is written
#                         to ~/.ssh/id_rsa and validated. When empty the key
#                         already present in ~/.ssh/id_rsa is used.
#   DEPLOY_KNOWN_HOSTS    optional known_hosts content, appended to the file.
#   SSH_HOST              required, the deploy host.
#   SSH_PORT              required, the deploy port.
#   SSH_USER              required, the deploy user.
#   SSH_PREFLIGHT_ATTEMPTS      optional, how many attempts (default 3).
#   SSH_PREFLIGHT_RETRY_WAIT    optional, seconds before the first retry
#                               (default 10). Every further retry waits twice
#                               as long, so a flaky network gets more room.
#
# Exit code 0 when the server accepted the key.

set -uo pipefail

attempts="${SSH_PREFLIGHT_ATTEMPTS:-3}"
retry_wait="${SSH_PREFLIGHT_RETRY_WAIT:-10}"

if [ -z "${SSH_HOST:-}" ] || [ -z "${SSH_PORT:-}" ] || [ -z "${SSH_USER:-}" ]; then
  echo "::error::SSH_HOST, SSH_PORT and SSH_USER are required to check the deploy key" >&2
  exit 1
fi

if ! printf '%s' "$SSH_PORT" | grep -Eq '^[0-9]+$' || [ "$SSH_PORT" -lt 1 ] || [ "$SSH_PORT" -gt 65535 ]; then
  echo "::error::SSH_PORT must be a number between 1 and 65535, got '$SSH_PORT'" >&2
  exit 1
fi

mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"

if [ -n "${DEPLOY_KEY:-}" ]; then
  printf '%s\n' "$DEPLOY_KEY" > "$HOME/.ssh/id_rsa"
  chmod 600 "$HOME/.ssh/id_rsa"
  if ! ssh-keygen -y -f "$HOME/.ssh/id_rsa" > /dev/null 2>&1; then
    echo "::error::the deploy key secret does not hold a valid private key" >&2
    exit 1
  fi
elif [ ! -f "$HOME/.ssh/id_rsa" ]; then
  echo "::error::the deploy key secret is empty" >&2
  exit 1
elif ! ssh-keygen -y -f "$HOME/.ssh/id_rsa" > /dev/null 2>&1; then
  echo "::error::the deploy key at $HOME/.ssh/id_rsa is not a valid private key" >&2
  exit 1
fi

if [ -n "${DEPLOY_KNOWN_HOSTS:-}" ]; then
  printf '%s\n' "$DEPLOY_KNOWN_HOSTS" > "$HOME/.ssh/known_hosts"
  chmod 600 "$HOME/.ssh/known_hosts"
elif [ ! -s "$HOME/.ssh/known_hosts" ]; then
  echo "::error::there is no known_hosts entry for $SSH_HOST:$SSH_PORT: set the SSH_KNOWN_HOSTS secret with the host key" >&2
  exit 1
fi

if ! ssh-keygen -F "[$SSH_HOST]:$SSH_PORT" -f "$HOME/.ssh/known_hosts" > /dev/null 2>&1 \
  && ! ssh-keygen -F "$SSH_HOST" -f "$HOME/.ssh/known_hosts" > /dev/null 2>&1; then
  echo "::error::the known_hosts entry does not contain $SSH_HOST:$SSH_PORT: update the SSH_KNOWN_HOSTS secret with the current host key" >&2
  exit 1
fi
printf 'Host *\n  HostKeyAlgorithms +ssh-rsa\n  PubkeyAcceptedAlgorithms +ssh-rsa\n' > "$HOME/.ssh/config"

output=""
attempt=1
while [ "$attempt" -le "$attempts" ]; do
  if output=$(ssh -p "$SSH_PORT" -o BatchMode=yes -o ConnectTimeout=15 \
      -o StrictHostKeyChecking=yes "$SSH_USER@$SSH_HOST" 'true' 2>&1); then
    echo "SSH preflight OK"
    exit 0
  fi
  echo "SSH preflight attempt $attempt/$attempts failed: $output" >&2

  case "$(printf '%s' "$output" | tr '[:upper:]' '[:lower:]')" in
    *"permission denied"* | *"publickey"* | *"authentication failed"* | *"access denied"*)
      echo "::error::the deploy key is not authorized on $SSH_USER@$SSH_HOST:$SSH_PORT. Add its public key in the hosting panel (SSH Keys) before releasing." >&2
      exit 1
      ;;
    *"host key verification failed"* | *"remote host identification has changed"*)
      echo "::error::the host key of $SSH_HOST:$SSH_PORT does not match the known_hosts entry. Update the SSH_KNOWN_HOSTS secret with the current host key." >&2
      exit 1
      ;;
  esac

  attempt=$((attempt + 1))
  if [ "$attempt" -le "$attempts" ]; then
    echo "SSH preflight: retrying in ${retry_wait}s" >&2
    sleep "$retry_wait"
    retry_wait=$((retry_wait * 2))
  fi
done

echo "::error::the deploy host $SSH_USER@$SSH_HOST:$SSH_PORT did not answer after $attempts attempts: $output" >&2
exit 1
