# Zim Connect

Zim Connect is a mobile-first Zimbabwe marketplace for products and local services.

## Phase 1: Rebrand and UI

- Rebranded visible website content to Zim Connect
- Zimbabwe-only location selectors and USD currency in the product listing UI
- Deep green, gold, white and dark text theme
- Navigation for Products, Services, Sell / Offer Service, My Orders and My Account
- Separate Services section with Zimbabwe service categories, town filter, provider registration preview and service request preview

The Phase 1 Services screens are UI previews only. Provider records and service requests are not yet connected to Supabase; these are planned for later phases.

## Hosting: Cloudflare Pages

This repository is a static website.

- Framework preset: None
- Build command: leave blank
- Build output directory: `/` (if Cloudflare rejects it, use `.`)
- Production branch: `main`
- Root file: `index.html`

If Cloudflare Pages is connected to this GitHub repository, a push to `main` should trigger a deployment automatically. Check **Workers & Pages → your Pages project → Deployments** and wait for the new production deployment to finish.

No build command or install command is required for this static HTML project.

## Supabase

The website uses the Supabase browser client with a publishable/anon key only. Never place a Supabase service-role key in the frontend or GitHub repository.

**Phase 1 requires no Supabase SQL changes.** Existing authentication and product database connections are retained. New service data tables will be designed with Row Level Security before service registration is connected in a later phase.

## Phase 1 test checklist

1. Open the homepage and confirm the Zim Connect name and green/gold theme.
2. Check the five navigation links on mobile and desktop.
3. Open Products and check the category filters.
4. Open Services and check service categories and town selector.
5. Open Offer a Service and Request a Service to inspect the UI previews.
6. Sign in and confirm the existing account/dashboard and product listing still work.

Do not treat the Phase 1 service forms as live submissions yet.


## Phase 2 — subscriptions

- Added the `subscriptions` table with row-level security.
- Pro is USD $10 for 30 days, activated only after an administrator approves the EcoCash payment reference.
- Free product accounts are limited by a database trigger to five active products.
- Seller dashboard displays the current plan, pending payment state, or remaining Pro days.
- Admin dashboard includes pending Pro payment approvals and rejections.
- EcoCash receiving number is intentionally not hardcoded; add the confirmed number before inviting sellers to pay.
- Service-provider listing limits will be enforced when service profiles are connected to the database.
- No new Cloudflare environment variables are required.
