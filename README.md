# Africa Connect

Africa Connect is a mobile-friendly marketplace for discovering products from African sellers and contacting sellers directly through WhatsApp.

## Hosting

This repository is a static website and can be deployed with Cloudflare Pages.

- Framework preset: None
- Build command: leave blank
- Build output directory: `/` (if the Pages dashboard rejects `/`, use `.`)
- Production branch: `main`

The website uses the Supabase JavaScript client from jsDelivr and connects to the configured Africa Connect Supabase project. Never add a Supabase service-role key to this repository.

## Features

- Browse active product listings
- Search and filter by category
- Seller account registration and sign-in
- Seller product publishing
- Direct WhatsApp contact with sellers

## Important

Before launch, test Supabase email confirmation, authentication, and row-level security policies. Keep the previous hosted site online until the Cloudflare deployment has been tested.
