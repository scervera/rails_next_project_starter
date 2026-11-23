# Deploying with `bin/kamal_deploy`

## What it does

`bin/kamal_deploy deploy <env>`:

1. Loads `config/deploy/project.env`, then `.env.<env>` (or `.env.<brand>.<env>` with `-b`, or
   `--env-file`). 1Password Environment mounts (named pipes) are streamed and never written to disk.
2. Resolves the target: `--server <host>` puts every role on one host; without it, every host list
   in the env file must be set (multi-server).
3. Shows a summary and asks for confirmation (production: type the environment name; CI: `--yes`).
4. Renders `apps/{api,web}/config/deploy.<env>.yml` and `apps/{api,web}/.kamal/secrets.<env>` from
   the templates + `env.manifest`, and refuses to continue if a secret leaked into YAML.
5. Checks SSH to every host.
6. API: releases nothing silently (a held deploy lock prompts), bootstraps Docker, boots Postgres /
   Redis only if they are not running, waits until they answer, builds + pushes the image with one
   pinned version, deploys, records the previous version for rollback.
7. Web: same build → deploy → record flow.

## First deploy checklist

- [ ] DNS: `FRONTEND_DOMAIN` and `API_DOMAIN` point at the web/API hosts (Cloudflare proxied for
      `SSL_MODE=cloudflare_origin`, DNS-only for `letsencrypt`).
- [ ] TLS: Cloudflare Origin certificate covering both names (and `*.domain` if
      `WILDCARD_SUBDOMAINS=true`) in the env file or `ssl-cert.pem` / `ssl-key.pem`.
- [ ] Registry access token in `KAMAL_REGISTRY_TOKEN`.
- [ ] `POSTGRES_PASSWORD`, `SECRET_KEY_BASE`, `JWT_SECRET_KEY` generated per environment; never reused.
- [ ] `RAILS_MASTER_KEY` in the env file, or `apps/api/config/master.key` present locally.
- [ ] `ssh -p <port> <user>@<host>` works with your key (`SSH_KEY_PATH` for non-default keys).
- [ ] `bin/kamal_deploy provision-hosts <env> --server <host>` (journald caps; host metrics optional).
- [ ] `bin/kamal_deploy generate <env> --server <host>` and read the generated YAML once.
- [ ] Deploy staging first; then `bin/ops db-backup staging` to prove backups work.

## Commands

```bash
bin/kamal_deploy deploy staging --server staging.example.com
bin/kamal_deploy deploy production -b acme --api --server app1.example.com
bin/kamal_deploy deploy production                     # multi-server
bin/kamal_deploy deploy production --skip-build --web  # redeploy an image already in the registry
bin/kamal_deploy generate production --server app1.example.com
bin/kamal_deploy preflight production --server app1.example.com
bin/kamal_deploy rollback production [--list | --version <v>] [--api|--web]
bin/kamal_deploy prune production                      # kamal prune all; keeps RETAIN_CONTAINERS
bin/kamal_deploy provision-hosts production [--check|--force]
bin/kamal_deploy cleanup production [--nuclear]        # DESTRUCTIVE (typed confirmation)
```

Iglesium-style flags still work: `-g <env>`, `--dev -p <env>`, `--rollback`, `--provision-hosts`,
`--maintenance-cleanup`, and `api` / `web` as positional selectors.

## Roles and hosts

| Kamal service / role | Single-server | Multi-server variable |
|----------------------|---------------|-----------------------|
| api / web (Puma, runs `db:prepare`) | `--server` | `API_WEB_HOSTS` |
| api / each role in `API_WORKER_ROLES` (Sidekiq) | `--server` | `API_<ROLE>_HOSTS` |
| api-postgres accessory | `--server`, bound to 127.0.0.1 | `API_POSTGRES_HOST`, port 5432 published |
| api-redis accessory | `--server`, bound to 127.0.0.1 | `API_REDIS_HOST`, port 6379 published |
| frontend / web (Next.js) | `--server` | `FRONTEND_WEB_HOSTS` |

Multi-server publishes 5432/6379 so app hosts can reach them. **Firewall them to the private
network.** The deploy verifies app hosts can reach both ports before deploying.

Only the API `web` role migrates. Workers wait for Postgres and start; Rails migration locks make
concurrent migrators fail instead of waiting.

## TLS modes (`SSL_MODE`)

| Mode | Use when |
|------|----------|
| `cloudflare_origin` (default) | Cloudflare proxied DNS, SSL "Full (strict)". Supports wildcard tenant subdomains. |
| `letsencrypt` | No Cloudflare. kamal-proxy issues certificates; single web host; no wildcards. |
| `none` | Another TLS terminator in front. |

## Troubleshooting

- **"Env file not found" with 1Password** — the mount is a FIFO; keep 1Password running and close
  other editor tabs on the file.
- **Deploy lock held** — someone else may be deploying. If stale: `--force-unlock` or `bin/ops lock-release <env>`.
- **Health check timeout** — `bin/ops logs <env> api`; the API answers `/health` before routing and SSL.
- **`--skip-build` pulls a missing tag** — set `KAMAL_SKIP_BUILD_VERSION` to a tag that exists in the registry.
- **Kamal fails on "No such image" after a healthy boot** — known Kamal 2.12 prune tag mismatch;
  the script treats it as success. Prune later with `bin/kamal_deploy prune <env>`.
