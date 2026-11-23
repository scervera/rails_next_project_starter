#!/usr/bin/env bash
# Tests for rails-next-project-setup itself. Fast path (default): no network, no Docker.
#   test/run-tests.sh            generate overlay-only projects, run their deploy tooling tests
#   test/run-tests.sh --full     also run `rails new` + create-next-app (network, ~3-5 min)

set -eo pipefail

SETUP="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok   $*"; }

bash -n "$SETUP/new-project" || fail "new-project syntax"
pass "new-project syntax"

# 1. Default roles, pgvector, brands
"$SETUP/new-project" --name "Test App" --domain test-app.example --registry-namespace tester \
    --dir "$TMP/a" --skip-rails --skip-next --pgvector --brands "alpha,beta" --dev-data docker --yes > "$TMP/a.log" 2>&1 \
    || { tail -40 "$TMP/a.log"; fail "generate default project"; }
grep -q "All .* deploy tooling checks passed" "$TMP/a.log" || fail "project tests did not run/pass"
grep -rn '{{[A-Z_]*}}' "$TMP/a" --exclude-dir=.github && fail "unrendered {{TOKEN}} left in output"
grep -q '\${{ github.ref }}' "$TMP/a/.github/workflows/ci.yml" || fail "GitHub Actions expressions must survive rendering"
[ -f "$TMP/a/.gitignore" ] && [ -f "$TMP/a/.dockerignore" ] && [ -f "$TMP/a/apps/web/.dockerignore" ] || fail "dot.* files not renamed"
[ ! -e "$TMP/a/env.deploy.example" ] || fail "env.deploy.example.tmpl must not be copied"
grep -q '^DEPLOY_ENVIRONMENT=staging' "$TMP/a/env.staging.example" || fail "staging example"
grep -q '^API_DOMAIN=api.test-app.example' "$TMP/a/env.production.example" || fail "production API domain"
grep -q '^# API_WORKER_HEAVY_HOSTS=' "$TMP/a/env.production.example" || fail "worker host examples"
grep -q 'POSTGRES_IMAGE=pgvector/pgvector:pg17' "$TMP/a/config/deploy/project.env" || fail "pgvector image"
grep -q 'BRANDS="alpha,beta"' "$TMP/a/config/deploy/project.env" || fail "brands"
[ -f "$TMP/a/apps/api/config/sidekiq_worker_light.yml" ] && [ -f "$TMP/a/apps/api/config/sidekiq_worker_heavy.yml" ] || fail "sidekiq role files"
[ -x "$TMP/a/bin/kamal_deploy" ] || fail "bin not executable"
grep -q 'ARG NEXT_PUBLIC_API_URL' "$TMP/a/apps/web/Dockerfile" || fail "Dockerfile ARG block not synced"
LC_ALL=C grep -l '[^ -~	]' "$TMP/a/apps/api/config/deploy.yml.template" "$TMP/a/apps/web/config/deploy.yml.template" "$TMP/a/config/deploy/env.manifest" && fail "generated deploy inputs must be ASCII"
( cd "$TMP/a" && NO_COLOR=1 bin/kamal_deploy deploy staging -b gamma --server x.example >/dev/null 2>&1 ) && fail "brand outside BRANDS must be rejected"
pass "default project: rendering, dotfiles, env templates, roles, brands"

# 2. Single worker role, no workers
"$SETUP/new-project" --name "Solo" --domain solo.example --registry-namespace tester --workers worker \
    --dir "$TMP/b" --skip-rails --skip-next --dev-data docker --yes > "$TMP/b.log" 2>&1 || { tail -30 "$TMP/b.log"; fail "generate single-worker"; }
[ -f "$TMP/b/apps/api/config/sidekiq_worker.yml" ] || fail "sidekiq_worker.yml"
"$SETUP/new-project" --name "No Jobs" --domain nojobs.example --registry-namespace tester --workers none \
    --dir "$TMP/c" --skip-rails --skip-next --dev-data docker --yes > "$TMP/c.log" 2>&1 || { tail -30 "$TMP/c.log"; fail "generate no-worker"; }
grep -q 'API_WORKER_ROLES=""' "$TMP/c/config/deploy/project.env" || fail "no workers"
pass "worker role variants: worker, none"

# 3. Refuses non-empty dir; --scripts-only upgrade
"$SETUP/new-project" --name "Test App" --registry-namespace t --dir "$TMP/a" --skip-rails --skip-next --yes >/dev/null 2>&1 \
    && fail "must refuse non-empty target without --force"
echo "# stale" >> "$TMP/a/bin/ops"
"$SETUP/new-project" --scripts-only "$TMP/a" > "$TMP/up.log" 2>&1 || { tail -20 "$TMP/up.log"; fail "--scripts-only"; }
grep -q '# stale' "$TMP/a/bin/ops" && fail "--scripts-only did not refresh bin/"
ls -d "$TMP"/a/bin.bak.* >/dev/null 2>&1 || fail "--scripts-only backup missing"
pass "non-empty dir guard, --scripts-only upgrade with backup"

if [ "${1:-}" = "--full" ]; then
    "$SETUP/new-project" --name "Full Stack" --domain full.example --registry-namespace tester --dir "$TMP/full" --dev-data docker --yes \
        > "$TMP/full.log" 2>&1 || { tail -60 "$TMP/full.log"; fail "full generation"; }
    grep -q 'queue_adapter = :sidekiq' "$TMP/full/apps/api/config/application.rb" || fail "application.rb patch"
    grep -q 'RAILS_DISABLE_SSL' "$TMP/full/apps/api/config/environments/production.rb" || fail "production.rb patch"
    grep -q 'output: "standalone"' "$TMP/full/apps/web/next.config.ts" || fail "next standalone"
    ( cd "$TMP/full" && bin/env-check --strict ) || fail "env-check --strict on a real app"
    pass "full generation with rails new + create-next-app"
fi

echo ""
echo "All rails-next-project-setup tests passed."
