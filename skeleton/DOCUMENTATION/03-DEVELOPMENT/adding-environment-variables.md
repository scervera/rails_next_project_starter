# Adding environment variables

A deployed env var is wired in exactly one place: `config/deploy/env.manifest`.
`bin/kamal_deploy` reads it to render Kamal YAML and secrets; `bin/env-check` checks that
everything else agrees with it.

## Steps

1. **Declare it** in `config/deploy/env.manifest`:

   ```
   STRIPE_SECRET_KEY        api:secret   required
   STRIPE_WEBHOOK_TOLERANCE api:clear    = 300
   NEXT_PUBLIC_STRIPE_KEY   web:public
   ```

   | Target | Goes to | Use for |
   |--------|---------|---------|
   | `api:secret` | `apps/api/.kamal/secrets.<env>` → container env | passwords, API keys, tokens |
   | `api:clear` | generated API deploy YAML → container env | non-secret settings |
   | `web:public` | web Docker build arg **and** runtime env | `NEXT_PUBLIC_*` only — shipped to browsers |
   | `web:clear` | web runtime env | server-side Next.js settings |
   | `web:secret` | `apps/web/.kamal/secrets.<env>` | server-side Next.js secrets |

   `required` blocks deploys while the value is empty. `= default` applies when empty and may
   reference other values, e.g. `= https://${API_DOMAIN}`.

2. **Document the value** in `env.staging.example` and `env.production.example` (empty for
   secrets, `# NAME=` if optional). Add a local value to `env.development.example` if dev needs it.

3. **Check the wiring**:

   ```bash
   bin/env-check --fix     # rewrites the NEXT_PUBLIC ARG block in apps/web/Dockerfile
   bin/env-check           # must report 0 errors
   ```

4. **Set real values** in `.env.<env>` (or the 1Password Environment) and deploy.
   `web:public` changes need a web image rebuild — a normal `bin/kamal_deploy deploy` does that;
   `--skip-build` would not.

## Rules enforced by tooling

- `DATABASE_URL` may only be `api:secret`; it is derived from `POSTGRES_PASSWORD` and the
  Postgres host, and generation aborts if it ever shows up in YAML.
- Generation aborts if any secret's value appears in generated deploy YAML.
- `NEXT_PUBLIC_*` must be `web:public` and vice versa.
- `env-check` warns about `ENV["X"]` / `process.env.X` reads that are not declared (they would
  be empty in production). Silence intentional ones with `# env-check: ignore X` in the manifest.
