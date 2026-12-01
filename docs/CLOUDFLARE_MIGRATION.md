# Cloudflare Workers migration (preparation; not production-ready)

Baseline: 064a43a54d22a67d53891bb3aeabe8b9c5a7372c

Worker: kgs-target. Build uses existing npm build, private API responses retain handler security controls. No DB migration or data copy. This branch does not deploy automatically.

## Before deployment
- Connect Cloudflare Workers Builds to this branch, use repository root, npm ci, and wrangler deploy only after the gates below.
- Set runtime secrets and variables securely in Cloudflare (never commit secret values): TARGET_RPC_SECRET, TARGET_COOKIE_SECRET, KGS_TARGET_INTEGRATION_SECRET, TARGET_SUPABASE_URL, TARGET_SUPABASE_PUBLISHABLE_KEY, KGS_IDENTITY_URL, TARGET_ALLOWED_ORIGINS and integration-specific secrets. Review all existing environment variable names and cross-app origin settings before release.
- Use new HTTPS origins only after all dependent apps have passed tests. Host-bound session cookies require re-login; do not copy session cookies.
- Run npm ci, npm test, npm run build and wrangler deploy --dry-run with a reviewed Wrangler release; test on Workers Free using non-production fixtures. Confirm 10 ms CPU, 100k requests/day shared account budget, authentication, cookie flags, origin rejection, security headers, and private API authorization. No production credentials in CI logs.
- Birthday cron /api/birthday-gifts/cron at 0 15 * * * UTC must be ported to an authenticated scheduled handler after integration verification; cron intentionally disabled in this preparation.
- Do not cut over production until KGS01 and wallet services are verified. Existing Vercel URLs cannot be reassigned to Cloudflare.
