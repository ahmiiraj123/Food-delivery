# Bitepilot | London delivery pilot
[Open the app](https://ahmiiraj123.github.io/Food-delivery/)

Shared sandbox. Use fictional data only. Select Sign in, choose a role and confirm. Use separate browser profiles for simultaneous roles.

|Role|Email|
|---|---|
|customer|customer@bitepilot.example.com|
|restaurant|restaurant@bitepilot.example.com|
|rider|rider@bitepilot.example.com|
|admin|admin@bitepilot.example.com|

All four test accounts use `Pilot!2026test`. Never use these public accounts for real deliveries. The restaurant login operates all three seed kitchens. Admin controls pilot records only. Rotate and remove these accounts before opening any production service.

Neon Auth issues a session cookie and JWT for the Data API. db/schema.sql is the base schema. db/pilot.sql contains the project-specific seed and RPC migration. Role mapping depends on the exact Neon Auth user IDs. No database password belongs in Pages. Guest catalogue comes from a Neon function with a bundled fallback. Signed-in data refreshes by polling. Cash collection is confirmed manually. WELCOME10 applies to food only. No Stripe charge, GPS, payout or real fulfilment. Rider earnings use a sample £3.50 rate.
## Stripe test setup
The checkout function at https://br-winter-math-bg1qfixh-checkout.compute.c-9.eu-central-1.aws.neon.tech/ also serves the guest menu. Set STRIPE_TEST_SECRET_KEY in the Neon checkout function's write-only secrets and configure Stripe sandbox checkout.session.completed to POST to this URL. Never commit keys. The handler retrieves the session directly from Stripe and verifies test mode, status, GBP amount and order UUID before releasing an awaiting order. Only test-mode keys are accepted. No refunds or expiry cleanup yet. Build with npm install @neondatabase/serverless esbuild then npx esbuild checkout.mjs --bundle --platform=node --format=esm --minify --outfile=index.mjs and deploy the bundled index.mjs to Neon. 
