# rails-next-project-setup

Scaffolds a **Rails API + Next.js** monorepo with the deploy and operations tooling distilled from
Iglesium: Kamal 2 deploys (single- or multi-server), Postgres/Redis accessories, Sidekiq roles,
rollback, host provisioning, day-2 ops, and a checked env-var pipeline.

It supersedes `generic-project-setup/`, which is a verbatim copy of Iglesium's `bin/` and
still contains ~140 Iglesium-specific references.

## Quick start

```bash
# Interactive wizard
rails-next-project-setup/new-project

# Scripted
rails-next-project-setup/new-project \
  --name "Acme Portal" --domain acme.com --registry-namespace acme \
  --workers "worker-light worker-heavy" --pgvector --dir ~/projects/acme-portal --git --yes
```

Requires `python3`, `envsubst` (gettext), and to generate the apps `rails` and `npx`. Kamal and
Docker are needed only to deploy. `--skip-rails` / `--skip-next` overlay the tooling onto apps you
already have.

Then, in the new project:

```bash
bin/dev                                                   # local stack
cp env.staging.example .env.staging                       # or a 1Password Environment mount
bin/kamal_deploy deploy staging --server staging.acme.com
```

## What it generates

```
apps/api/                    rails new --api (Postgres) + Sidekiq, rack-cors, dotenv, rspec
  Dockerfile                 repo-root build context; includes engines/ for path gems
  config/deploy.yml.template Kamal template (rendered per environment)
  config/sidekiq*.yml        one file per worker role + an all-queues dev file
  config/initializers/       /health middleware, CORS, Sidekiq, SMTP from env
apps/web/                    create-next-app (TS, App Router, Tailwind, src/)
  Dockerfile                 standalone output; managed NEXT_PUBLIC ARG block
  config/deploy.yml.template
  src/app/api/health/        kamal-proxy health check
bin/
  kamal_deploy               deploy | generate | preflight | rollback | prune | provision-hosts | cleanup
  ops                        console | logs | shell | migrate | seed | rails | dbconsole | db-backup | db-restore | restart | lock-release
  env-check                  verifies env wiring end to end (--fix, --strict)
  dev, dev-stop, restart, dev-logs, dev-docker
  provision_deploy_hosts     journald caps + optional host Alloy metrics
  test_deploy_scripts        tooling tests (no SSH); run in CI
  lib/                       common.sh, host_provisioning.sh, deploy_helpers.py
config/deploy/
  project.env                project identity (names, images, worker roles, dev ports)
  env.manifest               every deployed env var and where it goes
env.{development,staging,production,test}.example
docker-compose.yml           local Postgres/Redis; `app` profile runs the production images
.github/workflows/ci.yml     env-check + tooling tests, RSpec + RuboCop, Next lint + build
AGENTS.md, CLAUDE.md, README.md, DOCUMENTATION/
```

## Design

**`bin/` is project-agnostic.** No script contains a project name, domain, image, brand list or env
var list. Identity lives in `config/deploy/project.env`; env vars live in `config/deploy/env.manifest`.
As a result, fixes made here propagate to existing projects with one command:

```bash
rails-next-project-setup/new-project --scripts-only ~/projects/acme-portal   # backs up bin/ first, then runs the project's tests
```

**One line per env var.** In Iglesium, adding a variable means editing up to six places
(`API_ENV_*_VARS`, the `export` defaults in `kamal_deploy`, the deploy template, both web
Dockerfiles, env examples). Here, you add one line to `env.manifest`:

```
STRIPE_SECRET_KEY        api:secret   required
NEXT_PUBLIC_STRIPE_KEY   web:public
```

`kamal_deploy` renders the Kamal `env`, `builder.args` and secrets from it. `bin/env-check --fix`
syncs the web Dockerfile, and `bin/env-check` flags any `ENV[...]` / `process.env.X` read in code
that the manifest doesn't declare.

## Carried over from Iglesium

- 1Password Environment FIFO env files are streamed and parsed, never `source`d.
- `DATABASE_URL` is derived, URI-encoded, and kept in secrets only. Generation aborts if it shows up in YAML.
- `--server` is required for single-server deploys; multi-server mode requires every host list.
- Brand env files (`-b <brand>` → `.env.<brand>.<env>`) and `--env-file`.
- Postgres/Redis readiness is checked with `docker exec` (single-server binds them to loopback). Multi-server also checks that app hosts can reach ports 5432/6379.
- `rollback --list` only offers versions retained on every host of every role.
- The Kamal 2.12 "No such image" prune failure after a healthy boot is treated as success.
- A temporary `DOCKER_CONFIG` avoids macOS keychain prompts (now also keeps buildx builders).
- Minimal base `deploy.yml` + `-d <env>` destinations; native `kamal prune all`.
- `provision-hosts`: journald caps + host Alloy metrics; idempotent with a version marker.
- Iglesium-style flags still work: `-g`, `--dev -p`, `--rollback`, `--provision-hosts`, `--maintenance-cleanup`.

## Changed on purpose

| Iglesium behavior | Here | Why |
|---|---|---|
| `JWT_SECRET_KEY` regenerated on every full deploy | Taken from the env file, never generated | Rotating it logs every user out on each deploy |
| Random `RAILS_MASTER_KEY` if `master.key` is missing | Env value, else `master.key`, else stop | A random key can't decrypt credentials |
| Env parser keeps only the first line of quoted multi-line PEMs | Handles quoted and bare PEMs (tested) | The env examples document the quoted form |
| Empty optional vars delivered as `""` | Empty = not delivered | `""` defeats `ENV.fetch` defaults; an empty `SECRET_KEY_BASE` stops Rails booting |
| Secrets written unquoted / double-quoted | Single-quoted dotenv; escaped fallback | dotenv expands `$` in passwords |
| Every role runs `db:migrate` | Only API `web` runs `db:prepare`; workers wait | Concurrent migrators fail on the advisory lock |
| Workers stopped and accessories booted every deploy | Only when Postgres/Redis aren't running | Avoids needless Sidekiq downtime |
| Deploy locks auto-released | Prompt, or `--force-unlock` | A lock usually means someone else is deploying |
| `kamal build push` + `kamal deploy` compute versions separately | One pinned `--version` for both | Dirty trees get a random suffix, so the versions differ |
| Production deploys without confirmation in preset mode | Type the env name (or `--yes` in CI) | Guards against the wrong-target deploy |
| `dev-stop` kills every `rails` / `sidekiq` process on the machine | PID files + this project's ports only | Avoids killing other projects |
| Cleanup via `rm -rf` and `find /root -name '*postgres*'` | `kamal remove` (+ `--nuclear`) behind a typed `DELETE <env>` | Native, scoped, and auditable |
| Secret `.bak` copies left on disk | Atomic write, mode 600, no backups | Fewer stray secret copies |
| Nothing checks generated YAML for secrets | Aborts if any secret value appears in it | Prevents leaks into `docker inspect` / docs |

## Not included (add per project)

These are Iglesium product features, not skeleton concerns:

- Cloudflare for SaaS custom domains and frontend kamal-proxy host registration (`bin/lib/frontend_proxy_registration.sh`)
- WAL-G point-in-time backups and the platform SSH-key sync used by admin backup tooling (`bin/db_backups/`). The skeleton ships `bin/ops db-backup` / `db-restore` (pg_dump) as the baseline.
- App-level Grafana Alloy OTLP accessory (host-level metrics are included)
- Copying `DOCUMENTATION/08-USER-GUIDE` into the web image

## Testing this tool

```bash
rails-next-project-setup/test/run-tests.sh          # ~1 min: generates variants, runs their tooling tests
rails-next-project-setup/test/run-tests.sh --full   # + rails new and create-next-app (network)
```

Each generated project's `bin/test_deploy_scripts` runs `kamal_deploy generate` against fixture
env files in a temporary copy of the repo, checks quoting, leaks, empty-var handling and
host layouts, and validates the result with `kamal config` when Kamal is installed.
