# Bitepilot | London delivery pilot
[Open the app](https://ahmiiraj123.github.io/Food-delivery/)

Private pilot testers only. Use fictional data. Rotate previously published credentials before inviting testers.

Neon Auth issues a session cookie and JWT for the Data API. db/schema.sql is the base schema. db/pilot.sql contains the project-specific seed and RPC migration. Apply db/round2.sql after db/pilot.sql, then db/round3.sql and db/order-edits.sql. Role mapping depends on the exact Neon Auth user IDs. No database password belongs in Pages. Guest catalogue comes from a Neon function with a bundled fallback. Signed-in data refreshes by polling. Cash collection is confirmed manually. WELCOME10 applies to food only. No Stripe charge, GPS, payout or real fulfilment. Rider earnings use a sample £3.50 rate.
## Stripe test setup
The checkout function at https://br-winter-math-bg1qfixh-checkout.compute.c-9.eu-central-1.aws.neon.tech/ also serves the guest menu. Set STRIPE_TEST_SECRET_KEY in the Neon checkout function's write-only secrets and configure Stripe sandbox checkout.session.completed to POST to this URL. Never commit keys. The handler retrieves the session directly from Stripe and verifies test mode, status, GBP amount and order UUID before releasing an awaiting order. Only test-mode keys are accepted. Cash refunds are manual records. No Stripe refunds or session expiry cleanup yet. Build with npm install @neondatabase/serverless esbuild then npx esbuild checkout.mjs --bundle --platform=node --format=esm --minify --outfile=index.mjs and deploy the bundled index.mjs to Neon. 

## Pilot behaviour

- Restaurant URLs use #restaurant/1 through #restaurant/7. A basket belongs to one kitchen. Cart lines persist in this browser. A promo and tip last until checkout, clearing, replacement, or reload. WELCOME10 applies before the delivery fee, service fee and tip.
- Login and signup use Neon Auth. New users become customers on the server. A public test account shares order and review state between testers. Use a separate test login for independent reviews. Only use fictional details for orders and profile addresses.
- Use separate browser profiles to test all roles. Accept the order, choose prep time, start preparing and mark ready. A rider accepts a ready offer. The kitchen displays the pickup code. After assignment the customer displays the delivery code. Each must be entered by the rider. Eight failed attempts require an admin to unlock attempts. The original pickup code stays fixed.
- A scheduled ticket appears immediately in the kitchen. Dispatch opens 20 minutes before scheduled delivery. Times are estimates. The map uses illustrative London coordinates, a sample rider and OpenStreetMap. No device GPS is collected. Navigation opens an external Google Maps link.
- Promos, approvals and fees affect all testers. Garden Table was approved in the end-to-end test. Use Approvals to pause or re-enable a kitchen. A rejected rider offer is hidden for that rider. Earnings are estimates only, with no bank transfer. Diet, calories, allergens and photos are illustrative.
- Dish images in meals.js are generated samples. Sample image files in photos.js come from images.unsplash.com and are served with the site for predictable loading.

## Delivery and order controls

- Prices and fees are integer pence. Neon computes a rate for each kitchen and supported district. The base fee includes 3 km, then 20p for each additional started kilometre. Distances use approximate London district centres, with a configurable kitchen radius. An unknown postcode area cannot place an order. The basket estimates before postcode entry. Checkout requires a valid serviced postcode and verifies both fees and total before the order is stored. Each receipt shows the order's saved charges.
- Open Profile to add a fictional address. A new customer account can apply to become a partner. Approval changes the account role. The shared customer login is reserved for testing. Restaurant owners can add dishes and set London opening hours. Riders start offline.
- Customers can change time or instructions before acceptance. Cash orders also support changing quantities or cancelling before acceptance. Use Help / refund for other changes. An admin can respond in Inbox. Recording a cash refund is a separate manual confirmation.
- Inbox events persist in Neon. The push_state column is reserved for a future sender. No background pushes are sent. The map shows postcode areas, with illustrative route links and no live GPS.

### Round 4 pilot checks

Apply db/round4.sql after db/order-edits.sql. The pilot uses London hours, labelled sample reviews, dish-specific extras and a shared order ETA. Check replacement items for new extras before saving an amendment. Refund approvals record a decision only. Cash must be returned separately.

At 440px, fictional cash order #8 was amended, delivered and checked across four roles. All showed £30.45 after assignment. A £2.25 request received £1.50 approval without moving funds. The temporary onboarding kitchen was paused after testing.

## Release gate
Apply db/release.sql after round4. Pilot only. Historical approvals without audit metadata remain labelled. Replace shared identities and remove sample records in a separate production environment.

Only STRIPE_TEST_SECRET_KEY is wired. Production requires a new live payment integration. Proposed server settings below are reserved, inactive until implemented. Store private values only in the corresponding Neon function secret store.
- location function: LOCATION_ENABLED=false, LOCATION_TTL_SECONDS=120. Require consent and HTTPS device location, assigned-order access, expiry and stop on completion. No GPS key required for browser coordinates.
- notification sender: PUSH_ENABLED=false, VAPID_PRIVATE_KEY, VAPID_PUBLIC_KEY, VAPID_SUBJECT. Add authenticated subscription storage and a sender. Only the public key goes to clients. Worker displays generic alerts.
- payouts function: PAYOUTS_ENABLED=false, STRIPE_CONNECT_SECRET_KEY, STRIPE_CONNECT_WEBHOOK_SECRET. Complete Connect verification, ledger and idempotent transfers before enabling. No live payouts.
