# Ptryali Studio

A booking system for a two-room, self-photography studio. The customer view covers room and time selection, package pricing, and a deposit checkout. The operations dashboard gives owners and staff different tools for the same daily schedule.

![Customer booking preview with studio and package selection](docs/screenshots/booking.png)

## Run the demo

Use the Node version in `.node-version`, then run:

```sh
npm ci
npm run demo
```

Open [the booking page](http://127.0.0.1:3700/) or [the dashboard](http://127.0.0.1:3700/admin). The dashboard has **Preview as owner** and **Preview as staff** buttons. Use fictional guest details and an address such as `guest@example.test` in checkout, then choose FPX or DuitNow QR and complete the simulated payment. The new booking appears in the dashboard for the selected date.

The demo starts a temporary PostgreSQL instance on loopback and seeds fictional reservations. It accepts simulated payments and uses offline email samples. Changes are discarded when you stop it with **Ctrl+C**. No service accounts are required.

## What to try

- **Customer** · Compare room availability, choose a package and check the deposit and remaining balance. Complete a simulated payment and return to the calendar to see the confirmed slot disabled.
- **Staff** · Filter the daily schedule, open a booking, record an in-studio payment or review an arrival adjustment.
- **Owner** · Reschedule a booking, manage room photos and package settings, block or reopen dates, or pause new bookings with a public reason and expiry time.

## Project layout

| Path | Purpose |
| --- | --- |
| `src/app/` | Next.js booking flow, Owner and Staff dashboard, and responsive styles |
| `src/booking/` | Malaysia-time calendar, guest eligibility, prices in sen and confirmation formatting |
| `src/admin/` and `src/payments/` | Role-aware dashboard actions and verified payment state transitions |
| `supabase/` | PostgreSQL schema, constraints and fictional fixtures |
| `tests/` and `demo.mjs` | Disposable database, sample bookings, and local payment simulator |

Booking holds and confirmed sessions share a database-level overlap constraint per room. Different rooms can accept overlapping sessions. The payment callback is checked against the simulator’s transaction record before a booking becomes confirmed.

Run `npm run check` for lint, TypeScript and the Next.js build.
