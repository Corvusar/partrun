#!/usr/bin/env bash
set -euo pipefail
umask 022

repo=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
git -C "$repo" diff --quiet HEAD -- server deploy || {
    printf 'Commit backend or deployment changes before deploying.\n' >&2
    exit 1
}
revision=$(git -C "$repo" rev-parse HEAD)
release="/opt/partrun/releases/$revision"

if ! id partrun >/dev/null 2>&1; then
    sudo -n useradd --system --user-group --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin partrun
fi
sudo -n -u postgres psql -v ON_ERROR_STOP=1 <<'SQL'
SELECT 'CREATE ROLE partrun LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION'
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'partrun') \gexec
SELECT 'CREATE DATABASE partrun OWNER partrun'
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'partrun') \gexec
REVOKE CONNECT ON DATABASE partrun FROM PUBLIC;
SQL
sudo -n -u partrun psql -d partrun -v ON_ERROR_STOP=1 -Atqc 'SELECT current_user' | grep -qx partrun

sudo -n install -d -m 755 /opt/partrun/releases "$release"
if ! sudo -n test -f "$release/.ready"; then
    git -C "$repo" archive HEAD server | sudo -n tar -x -C "$release" --no-same-owner
    sudo -n python3 -m venv "$release/venv"
    sudo -n "$release/venv/bin/pip" --disable-pip-version-check install -r "$release/server/requirements.txt"
    sudo -n touch "$release/.ready"
fi

prior=$(readlink /opt/partrun/current || true)
sudo -n ln -sfn "$release" /opt/partrun/current
sudo -n install -m 644 "$repo/deploy/partrun.service" /etc/systemd/system/partrun.service
sudo -n systemctl daemon-reload
sudo -n systemctl enable partrun.service
sudo -n systemctl restart partrun.service
for attempt in {1..12}; do
    if curl -fsS --max-time 2 http://127.0.0.1:18771/health; then
        printf '\nDeployed %s\n' "$revision"
        exit 0
    fi
    sleep 1
done
if [[ -n "$prior" ]]; then
    sudo -n ln -sfn "$prior" /opt/partrun/current
    sudo -n systemctl restart partrun.service
fi
sudo -n journalctl -u partrun.service -n 20 --no-pager >&2
exit 1
