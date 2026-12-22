# Bitepilot
[London food delivery](https://ahmiiraj123.github.io/Food-delivery/)

Sign up, open Profile and apply as a restaurant or courier. New partners need administrator review. Cash on delivery only. Complete the operator fields on all four policy pages before trading.

Apply db/public.sql after db/release.sql. Run db/bootstrap.sql in Neon SQL Editor once with the verified owner UUID. Never put credentials in the repository. Staff use individual logins. GPS requires HTTPS, foreground permission and an active trip. Position visibility expires after 120 seconds.

Configure STRIPE_TEST_SECRET_KEY and STRIPE_WEBHOOK_SECRET only on the checkout function. Keep live payments disabled. Set VAPID_PUBLIC_KEY, VAPID_PRIVATE_KEY and VAPID_SUBJECT (mailto: followed by a monitored address) on the checkout function only. Generate a P-256 Web Push key pair in a trusted secret manager. Only the public key is returned. Order transitions queue customer alerts. The app calls /dispatch on status changes. For retry coverage add an authenticated scheduled dispatch. Expired push endpoints are removed on HTTP 404 or 410.

Stripe sandbox webhook events at the checkout root are checkout.session.completed, checkout.session.expired, checkout.session.async_payment_succeeded and checkout.session.async_payment_failed. Session reconciliation verifies GBP, amount, mode and order reference. The webhook must use the raw signed body. Browser returns use a server-side lookup. Install with npm ci. Bundle checkout.mjs for Neon Node 24 with esbuild --bundle --platform=node --format=esm --minify --banner:js="import {createRequire} from 'node:module';const require=createRequire(import.meta.url);" --outfile=index.mjs and zip index.mjs. No automatic settlements.