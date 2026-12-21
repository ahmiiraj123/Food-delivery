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

Neon Auth issues a session cookie and JWT for the Data API. db/schema.sql is the base schema. db/pilot.sql contains the project-specific seed and RPC migration. Role mapping depends on the exact Neon Auth user IDs. No database password belongs in Pages. Guest catalogue is a snapshot. Signed-in data refreshes by polling. Cash collection is confirmed manually. WELCOME10 applies to food only. No Stripe charge, GPS, payout or real fulfilment. Rider earnings use a sample £3.50 rate.