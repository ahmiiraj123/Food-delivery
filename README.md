# Bitepilot
[London food delivery](https://ahmiiraj123.github.io/Food-delivery/)

Sign up, open Profile and apply as a restaurant or courier. New partners need administrator review. Cash on delivery only. Complete the operator fields on all four policy pages before trading.

Apply db/public.sql after db/release.sql. Run db/bootstrap.sql in Neon SQL Editor once with the verified owner UUID. Never put credentials in the repository. Staff use individual logins. GPS requires HTTPS, foreground permission and an active trip. Position visibility expires after 120 seconds.

Configure STRIPE_TEST_SECRET_KEY and STRIPE_WEBHOOK_SECRET only on the checkout function. Keep live payments disabled. Push needs a server sender and VAPID configuration. No automatic settlements.