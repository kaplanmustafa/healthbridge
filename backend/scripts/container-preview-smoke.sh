#!/usr/bin/env bash
# Exercise the final, pruned runtime image from a separate network peer.
# All values/databases are disposable synthetic CI fixtures.
set -euo pipefail
network=hb-preview-smoke
db=hb-preview-smoke-db
api=hb-preview-smoke-api
image=healthbridge-backend-smoke
cleanup() {
  docker rm -f "$api" "$db" >/dev/null 2>&1 || true
  docker network rm "$network" >/dev/null 2>&1 || true
}
trap cleanup EXIT
docker network create "$network"
docker run -d --name "$db" --network "$network" \
  -e POSTGRES_USER=preview -e POSTGRES_PASSWORD=synthetic-ci-only \
  -e POSTGRES_DB=preview postgres:17 >/dev/null
ready=false
for i in $(seq 1 30); do
  if docker exec "$db" pg_isready -h 127.0.0.1 -U preview -d preview >/dev/null 2>&1; then
    ready=true
    break
  fi
  sleep 1
done
test "$ready" = true
docker run -d --name "$api" --network "$network" \
  -e RENDER=true -e HOST=127.0.0.1 -e PORT=10000 \
  -e HEALTHBRIDGE_PREVIEW_ONLY=true \
  -e HEALTHBRIDGE_ENCRYPTION_KEY="$(node -e 'process.stdout.write(require("node:crypto").randomBytes(32).toString("base64"))')" \
  -e HEALTHBRIDGE_PREVIEW_OWNER_HASH="$(node -e 'process.stdout.write(require("node:crypto").randomBytes(32).toString("hex"))')" \
  -e "DATABASE_URL=postgresql://preview:synthetic-ci-only@$db:5432/preview" \
  "$image" >/dev/null
# A localhost-only listener cannot pass this check: the fetch runs in a different container.
if ! docker run --rm --network "$network" "$image" node -e '
  const assert = require("node:assert/strict");
  const origin = "http://hb-preview-smoke-api:10000";
  (async () => {
    for (let i = 0; i < 45; i++) {
      try {
        const r = await fetch(origin + "/livez", {signal: AbortSignal.timeout(1000)});
        assert.equal(r.status, 200);
        assert.deepEqual(await r.json(), {status:"ok",mode:"synthetic-preview"});
        const db = await fetch(origin + "/healthz", {signal: AbortSignal.timeout(1000)});
        assert.equal(db.status, 200);
        assert.deepEqual(await db.json(), {status:"ok",mode:"synthetic-preview"});
        assert.equal((await fetch(origin + "/v1/tokens", {signal: AbortSignal.timeout(1000)})).status, 401);
        console.log("Synthetic container network smoke passed");
        return;
      } catch { await new Promise(resolve => setTimeout(resolve, 1000)); }
    }
    throw new Error("Synthetic container network smoke failed");
  })().catch(() => { console.error("Synthetic container network smoke failed"); process.exit(1); });
'; then
  docker logs "$api" 2>&1 | grep -E '^HealthBridge API listening port=[0-9]+ binding=(all_ipv4|loopback|other)$|^API startup failed stage=(listen_config|app_init|http_listen)$' || true
  exit 1
fi
