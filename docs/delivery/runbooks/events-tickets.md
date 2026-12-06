# Runbook — selling tickets to a club social

What a volunteer does to put a social on sale, and what to do when something goes wrong.

**Nothing on this page is optional and the order matters.** Step 4 is the one that starts taking
money, and every step before it is what makes that safe.

---

## What ships, and why nothing is on sale

`store.socials` holds one row — `christmas-party-2026` — and almost everything about it is now
supplied: **Saturday 12 December 2026 at The Cock & Tail, 7:30pm–1am, 18+**, at **£10**. All of
it was given on 5 September 2026; the booking has been held since January.

**The £10 is confirmed** — decision 010, settled on 6 September 2026 after a day as a
provisional £12.

`capacity` is null, which means no limit — nobody has said what the room holds. **`sales_open_at`
is null**, which is what actually keeps tickets from being sold.

**There are two independent reasons nothing can be sold today**, and both have to be undone
deliberately:

- `sales_open_at` is null, and a null there reads as _never opens_ rather than _no lower
  bound_. Setting it starts selling tickets unattended.
- **None of the three Worker secrets is installed**, so even an open window could not hold a
  ticket or record a payment.

`/events/christmas-party-2026/` renders the date, the time, the venue, the price and the age
limit, and says tickets are not on sale — all of which is true.

⚠️ **The age limit is displayed and is not enforced.** Nothing here collects a date of birth to
check it against, and collecting one to sell a party ticket is the minimisation breach this
schema exists to avoid. That is what the club already does — the 2025 page stated 18+ as prose
and the door enforced it. Asking at the point of sale is a `required_consents` entry and needs
wording first.

---

## 0. Before anything can be sold

### 0.1 — The three Worker secrets

Three, and they are `store`'s own rather than shared with `entries`. That is
[ADR-033](../../architecture/decisions/adr-033-a-ticket-is-not-an-entry.md): one key opening two
doors is one rotation closing both.

⚠️ **`--env production --config apps/main/wrangler.jsonc`, run from `platform/`, and all of it
matters.** `wrangler.jsonc` declares the live Worker under `env.production` as
`src-main-production`; without those flags the secret is set on the default `src-main`
environment instead, which is not what serves the site. **It reports success either way** —
the ticket path simply stays dead, `create_pending_purchase()` keeps answering `bad_key`, and
nothing says why. This runbook had the flags missing until 7 September 2026; the race's own
step 16 has always carried them, and is the form to copy.

```bash
cd platform && npx wrangler secret put STORE_ENTRY_KEY --env production --config apps/main/wrangler.jsonc
```

```bash
cd platform && npx wrangler secret put STORE_WEBHOOK_KEY --env production --config apps/main/wrangler.jsonc
```

Generate each with 32 random bytes, and **never commit either**:

```bash
node -e "console.log(require('node:crypto').randomBytes(32).toString('hex'))"
```

### 0.2 — Their digests, in the database

The database holds only the SHA-256, never the key. Both ship **null**, which refuses
everything — so until this is done, nothing can hold a ticket and nothing can be marked paid.

```bash
node -e "console.log(require('node:crypto').createHash('sha256').update(process.argv[1],'utf8').digest('hex'))" "$KEY"
```

Then, against production, one `update` per key:

```sql
update store.api_secrets set key_sha256 = '<digest>', updated_at = now() where name = 'entry';
update store.api_secrets set key_sha256 = '<digest>', updated_at = now() where name = 'stripe';
```

### 0.3 — The Stripe endpoint

**A human's job, because it needs the production URL**, exactly like the race webhook's.

In the Stripe dashboard, add an endpoint at:

```
https://new.southvillerunningclub.co.uk/events/stripe-webhook
```

Subscribe it to **`checkout.session.completed`** and nothing else. Take the signing secret it
gives you and set it:

```bash
cd platform && npx wrangler secret put STORE_STRIPE_WEBHOOK_SECRET --env production --config apps/main/wrangler.jsonc
```

⚠️ **This is a second endpoint, not a second subscription on the race's.** The signing secret is
per endpoint, and `/nn/stripe-webhook` verifies against `STRIPE_WEBHOOK_SECRET` while this one
verifies against `STORE_STRIPE_WEBHOOK_SECRET`. Pointing the race endpoint at this URL, or
sharing one secret, breaks both.

### 0.4 — Verify, with a real signed event

Do not skip this. Until a real Stripe delivery has been seen to reach `paid`, the digest in
step 0.2 is unproven — and a wrong digest looks exactly like a working system right up until
somebody pays.

Send a test event from the Stripe dashboard and check the Worker log. Every answer is in this
table, and the **body** is what distinguishes them — `wrangler tail` prints the Worker's outcome
(`Ok`) rather than the status, so read the endpoint's own **Event deliveries** tab, or the log
line the Worker writes beside each.

| Response | Log line | What it means |
| --- | --- | --- |
| **200 `no such session`** | `store: checkout.session.completed … → no_such_session` | ✅ **The pass for a test event.** The signature verified, the key was accepted, and there is no purchase with that session id — which is correct, because the test payload invents one. This is the only answer that proves *both* keys |
| **200 `paid`** | `… → paid` | A real purchase, recorded |
| **200 `already_paid`** | `… → already_paid` | A retry of one already recorded. Stripe retries for three days; this is a success |
| **200 `not paid`** | `Store webhook completed session was not paid` | The session carried `payment_status` other than `paid`. Should not happen while only cards are enabled |
| **400 `signature`** | `Store webhook signature rejected — …` | Wrong signing secret — commonly the race endpoint's, or an endpoint created in **test** mode against live keys |
| **503 `not configured`** | `… with no STORE_STRIPE_WEBHOOK_SECRET bound` | A secret is missing, or went to the wrong Worker — check `--env production --config apps/main/wrangler.jsonc` |
| **503 `retry unavailable`** | `store.record_checkout_event unavailable — bad_key` | The `stripe` digest in `store.api_secrets` does not match `STORE_WEBHOOK_KEY`. Redo step 0.2 |

Every failure above is safe: Stripe retries for three days, which outlives any fix.

⚠️ **`503 retry unavailable` meant two different things until 13 September 2026**, and only one
of them was a credential problem. `store.record_checkout_event()` answered `ok = false` for an
unrecognised session as well as for a refused key, and the Worker reported both as `bad_key` —
so the endpoint's own test event produced a log line naming a digest that was perfectly correct,
and Stripe retried for three days on something that could never succeed. Fixed by
`20260914170000`, which makes an unrecognised session `(true, 'no_such_session')` — matching
what `entries.record_checkout_event()` has always answered. **On a Worker or a database older
than that, read a `retry unavailable` from a test event as "signature verified, step 0.2
unproven" rather than as a wrong digest.**

---

## Going live on Friday 18 September 2026

**The club's target: the page visible and tickets on sale, both on Friday 18 September.** That
is 12 days from when this was written and 85 days before the party.

⚠️ **The race is selling right now.** Confirmed against production on 7 September 2026:
`/nn/2026/places-remaining/` answered `{"capacity":250,"remaining":140}` — **110 places sold,
on live Stripe keys**. Everything below therefore deploys onto a platform taking real money
from real runners, which changes two things:

- **The migration discipline is not theoretical.** `ls` the migrations directory after any
  rebase and check this branch's files sort last. Two pull requests merged out of timestamp
  order stop `db push` dead — not the offending migration, _the whole push_ — and the symptom
  reaching a volunteer is race entries failing with _"the club's database could not be
  reached"_ on a database that is perfectly healthy. Six hours, once already, with nobody
  paying at the time. Now somebody would be.
- **The Stripe side is already live, which removes the biggest unknown.** `STRIPE_SECRET_KEY`
  is shared with the race and is a live key, so tickets will charge real cards the moment the
  three store secrets are in. ⚠️ **The new webhook endpoint must therefore be created in live
  mode** — a test-mode endpoint is a different object with a different signing secret, and one
  created in the wrong mode simply never fires. The symptom is a ticket paid for in Stripe and
  never confirmed on the site.


### The schedule

| When              | What                                                                                                                                                      | Whose       |
| ----------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------- |
| **Now**           | Merge. Nothing is visible and nothing can be sold: `published` is false, `sales_open_at` is null, no keys are installed                                   | —           |
| **By Fri 11 Sep** | Steps 0.1 and 0.2 — generate the three secrets, `wrangler secret put` each, install the two digests                                                       | A volunteer |
| **By Fri 11 Sep** | Step 0.3 — create the second Stripe endpoint at `/events/stripe-webhook`, subscribed to `checkout.session.completed` only, and set its signing secret     | A volunteer |
| **By Sun 13 Sep** | Step 0.4 — send a test event from the Stripe dashboard and watch it reach the Worker. **Until a real signed event has been seen, the digest is unproven** | A volunteer |
| — | ~~Confirm `RESEND_API_KEY` is bound~~ — **already done**, 25 August 2026. The race path uses the same key, and the ticket drain authenticates with `STORE_WEBHOOK_KEY` rather than a new Resend credential | — |
| **Tue 15 Sep**    | Read the page as a member would: `/events/`, the party page, the completion page                                                                          | Either      |
| **Thu 17 Sep**    | Re-read step 2 and confirm £10 is still the price. It is the last moment repricing is free                                                                | A volunteer |
| **Fri 18 Sep**    | The rehearsal below, then publish, then open sales — **in that order**                                                                                    | A volunteer |

### On the day

**Do it in this order and not another.** Opening the window before the entry key is installed
is opening it unprotected — [ADR-029](../../architecture/decisions/adr-029-holding-a-place-takes-a-key.md)
found that on the race path four days after shipping it.

1. **Publish the page.** `update store.socials set published = true where slug = 'christmas-party-2026';`
2. **Open sales.** Step 4 below, including its price check.
3. **Buy one ticket yourself, with a real card.** Check Stripe shows the payment, the row
   reaches `paid`, and the confirmation email arrives.
4. **Refund yourself** — see below, because there is no button for it.
5. **Then tell people.**

⚠️ **There is deliberately no tester mechanism here, and it is not needed.** The race has an
`nn-tester` role and a £1 fee because a test entry consumes one of 250 places. **A party ticket
does not**: `capacity` is null, so a ticket bought during the rehearsal is simply a ticket
sold. The worst case of a member finding the page in the minutes between step 2 and step 5 is
that they have bought a ticket at the right price — which is what the page is for.

### Refunding, which has no button

⚠️ **Nothing in this platform writes `refunded` for a ticket.** ADR-033 records that as not
built. So a refund is two steps by hand, and the order matters:

1. **Refund in the Stripe dashboard first.** The money is what the person is waiting for.
2. **Then update the row:**

```sql
update store.ticket_purchases
   set status = 'refunded', refunded_at = now()
 where id = '<purchase id>';
```

**That second statement sends the refund email on its own** — the trigger fires on the
`paid` → `refunded` transition, exactly as it would if a function had done it. Verified against
a real local database rather than assumed.

⚠️ **A partial refund is not available at all.** `refundPayment()` sends no `amount`, so there
is no way to return a difference — which is why the price check before opening sales is a step
rather than a suggestion.

---

## Making the page visible

**A social is invisible until somebody publishes it.** `store.socials.published` defaults to
false, so the Christmas party ships hidden: `/events/christmas-party-2026/` answers **404**,
and the link to it on `/events/` is not there — the page says "Nothing is coming up just now"
instead.

⚠️ **404, not a "coming soon" page, and that is deliberate.** An unpublished social is
indistinguishable from one that never existed: `social_state()` answers nothing for both, so
nobody can guess an address and learn that the club is planning something.

Publishing is one `update` and no deploy:

```sql
update store.socials set published = true where slug = 'christmas-party-2026';
```

The page is live on the next request. Hiding it again is the same statement with `false`.

**This is separate from selling.** A published social with no sales window is exactly the
state the party will be in between the club announcing it and tickets going on sale — the page
shows the date, the venue and the price, and says tickets are not on sale yet. Publishing does
not open sales; step 4 does.

---

## 1. Confirm the details

**The date, the venue, the times and the age limit are already set**, in two dated migrations,
so they are in the schema rather than in anybody's `psql` history.

The only thing left is `capacity` — what the room actually holds — and only once somebody has
said:

```sql
update store.socials set capacity = 120 where slug = 'christmas-party-2026';
```

`capacity` null means no limit, which is what it is today. Set it to the room's real number if
there is one — **the count is in tickets, not purchases**, so a purchase of four takes four.

**Every value above is an illustration of the shape, not a fact.** Do not run it as written.

**Every value above is an illustration of the shape, not a fact.** Do not run it as written.

The page picks all of this up on the next request. No deploy.

---

## 2. Confirm the price

**There is already a `standard` ticket type at the confirmed £10.** Changing it is an
`update`, not a second row:

```sql
update store.ticket_types kind
   set price_pence = 1200
  from store.socials social
 where social.id = kind.social_id
   and social.slug = 'christmas-party-2026'
   and kind.code = 'standard';
```

**Pence, as an integer**, and this row is the only definition of the price — there is
deliberately no Stripe Product or Price object. A price held in two systems is a price that will
disagree with itself, and the copy that is wrong will be the one in the dashboard nobody opened.

**Editing this is safe right up until sales open and not after.** `ticket_purchases.
amount_pence` records what was actually charged, precisely so that a later edit here cannot
rewrite somebody's receipt — but somebody who bought at the old price paid the old price, and
that is a conversation rather than a query.

The form still will not appear: `sales_open_at` is still null.

---

## 3. Check it on the page

Load `/events/christmas-party-2026/`. It should now show the date, the time, the venue and the
price, and still say tickets are not on sale.

**If it still says "to be confirmed", stop.** The page is reading the database and the database
does not have what you think it has — do not go on to step 4.

---

## 3b. If the date or the venue ever moves, regenerate the poster

⚠️ **The poster is the one published fact that an `update` cannot fix.** Everything else on
`/events/christmas-party-2026/` is painted from `store.socials`, so changing a fact is a
database write and no deploy — but `apps/main/public/src-christmas-party-2026-1080.webp` has
**Saturday 12 December** and **The Cock & Tail** baked into the artwork.

So a change to either leaves the page correcting itself in text while the picture beside it
goes quietly stale, **and a visitor believes the picture**. That is the worse half of the
failure, which is why this step exists rather than being left to somebody noticing.

The artwork is generated by a script the club holds (`poster.py`), which takes the date and
venue as configuration and also produces a **details-free variant** — use that one if a date
is in doubt rather than publishing a poster that states the wrong day. Re-export at 1080×1080,
convert to WebP at quality 80 (about 105KB, in line with the one other raster this repository
commits), and replace the file.

---

## 4. Open sales

⚠️ **This is the step that starts taking money.** Steps 0.1 to 0.4 must be done and verified
first: opening the window before the entry key is installed is opening it unprotected, which is
[ADR-029](../../architecture/decisions/adr-029-holding-a-place-takes-a-key.md)'s finding.

⚠️ **Check the price on the page is the price that was agreed, before you run this.** It is
£10 and confirmed, so this is a verification rather than a decision — but it is the last moment
it is cheap. **From the moment this `update` lands, that integer is what a card is charged**,
there is deliberately no second copy of it in Stripe to compare against, and repricing after
somebody has bought means they paid the old price:

```sql
select kind.price_pence
  from store.ticket_types kind
  join store.socials social on social.id = kind.social_id
 where social.slug = 'christmas-party-2026';
```

Expect `1000`. If it is anything else, go back to step 2 — **do not open sales and fix the
price afterwards**, because refunding a difference is a partial refund, which this platform
deliberately cannot make.

```sql
update store.socials
   set sales_open_at  = timestamptz '2026-10-01 07:00+01',
       sales_close_at = timestamptz '2026-11-28 17:00+00'
 where slug = 'christmas-party-2026';
```

**The two do not share a UTC offset**, and that has bitten this platform before: the clocks go
back on 25 October 2026, so a window spanning it is BST at one end and GMT at the other. Write
the offset explicitly rather than letting the session's timezone decide.

Buy one ticket yourself with a real card and check that:

1. Stripe Checkout opens for the right amount.
2. The purchase reaches `paid` in `store.ticket_purchases`.
3. A confirmation email arrives.

Then refund it in the Stripe dashboard.

---

## 4b. If sales close with tickets left, and the club wants to keep selling

**When `sales_close_at` passes, the page says _"Ticket sales have closed"_ on its own.** That
is the window working, not a fault. To reopen, move the date forward by hand. It takes effect at
once and needs no deploy:

```sql
update store.socials
   set sales_close_at = timestamptz '2026-12-12 19:30+00'
 where slug = 'christmas-party-2026'
returning sales_open_at, sales_close_at;
```

Write the offset explicitly. December is `+00`; a date in BST is `+01`. The new date must be
later than `sales_open_at`, or a check constraint refuses it.

**This happened on 6 December 2026.** Sales closed at the end of 5 December, as
`20260914180000` set, with 37 of the 100 tickets left. At Bindal's request they were reopened
until the party starts, 19:30 on Saturday 12 December.
`20261206090000_store_christmas_party_2026_sell_until_the_start.sql` records it.

⚠️ **Anybody who buys after the original date is not in the caterer's numbers**, which is why
the date was a week early. Whoever is on the door finds late buyers at `/admin/events/`.

---

## Who has bought a ticket

`/admin/events/`, if you hold `src-admin` (or any role carrying `store.ticket.read`).

The index lists every social with what has been sold against it, and whether it is selling —
**"No price set" and "Not on sale" are different answers**, because one is waiting on the
committee and the other on step 4 below. Click through to a social for its buyers: every
purchase, paid, held and abandoned, with the name, the email address and how many tickets.

**A director grants the role at `/admin/people/`.** It takes a minute and no deploy.

The rest of this section is the SQL behind the same questions, for when the page is not enough.

---

## When somebody says they paid and heard nothing

**Check in this order.**

**Is the purchase `paid`?**

```sql
select status, ticket_no, quantity, amount_pence, attention, created_at, paid_at
  from store.ticket_purchases
 where purchaser_email = 'them@example.com'
 order by created_at desc;
```

- `paid` — the payment is recorded. The problem is the email; carry on below.
- `pending` — the webhook has not landed. Check the Stripe dashboard's delivery log for this
  endpoint. **Do not tell them nothing was charged** until you have looked at Stripe.
- `expired` — the hold lapsed. If Stripe shows a payment anyway, that is a late webhook and it
  will still be recorded when it arrives; the purchase is never refused for being late.

**Is the message owed, and what happened to it?**

```sql
select template, status, attempts, last_error, created_at, sent_at
  from store.email_outbox
 where purchase_id = '<id>';
```

- No row and the purchase is `paid` — a defect. The trigger writes the row in the same
  transaction as the payment, so this should be impossible.
- `pending` with `attempts = 0` — nothing has drained. Check `RESEND_API_KEY` and
  `STORE_WEBHOOK_KEY` are both set on the Worker; the drain returns silently when either is
  missing, and that is deliberate.
- `failed` — three attempts have gone. `last_error` carries a status code and never the
  provider's own text.
- `sent` — the club sent it. Spam folder, almost always.

**Nothing can lose a message; it can only be late.** The row is written with the payment, so
there is always something to look at.

---

## Anything flagged for a human

The five-minute cron logs:

```
store: N ticket purchase(s) need a human, oldest Nh
```

It repeats until somebody clears the flag, which is the whole mechanism — one line at 02:14 is
an artefact nobody sees.

```sql
select id, ticket_no, attention, amount_pence, quantity, created_at
  from store.ticket_purchases
 where attention is not null and attention_resolved_at is null;
```

| `attention`        | What happened                                           | What to do                                                                                         |
| ------------------ | ------------------------------------------------------- | -------------------------------------------------------------------------------------------------- |
| `amount_mismatch`  | Stripe charged a different amount from the one recorded | Reconcile against Stripe. The purchase **is** paid — the flag is about the figure, not the payment |
| `over_capacity`    | The payment arrived when the room was full              | Somebody has paid and may have no place. Decide whether to honour it or refund by hand             |
| `already_refunded` | A payment arrived for something already refunded        | Reconcile in Stripe                                                                                |

Clear it when it is dealt with:

```sql
update store.ticket_purchases set attention_resolved_at = now() where id = '<id>';
```

---

## What this cannot do yet

Stated plainly, so nobody goes looking for a button that is not there —
[ADR-033](../../architecture/decisions/adr-033-a-ticket-is-not-an-entry.md) says why for each.

- **Who is coming is `/admin/events/`**, behind `store.ticket.read`, which `src-admin` carries.
  The queries below still work and are what to reach for when the page cannot answer something
  — there is no export, so anything you need as a file comes from here.
- **There is no cancel or refund button.** Refund in the Stripe dashboard, then set the row's
  status by hand — the `ticket_refunded` email fires from that transition on its own.
- **Nobody's name is held except the buyer's.** The door list is "this person, plus N".
- **Dietary requirements are not stored.** The confirmation email asks people to reply, and the
  answers are in the club's mailbox.
