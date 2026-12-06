-- The 2026 Christmas party sells tickets until the party starts, not until 5 December.
--
-- **Done by hand in production first, on Sunday 6 December 2026 at about 08:30 UTC**, at
-- Bindal's request, as one `update` run against production through the Supabase API (the
-- statement below, without the guard). This migration is the written record of that step and
-- brings every other database into line with it. It changes nothing in production.
--
-- ---------------------------------------------------------------------------------------
-- What happened
-- ---------------------------------------------------------------------------------------
-- `20260914180000` set `sales_close_at` to `2026-12-06 00:00+00`, the end of Saturday
-- 5 December. That gave the club the week before the party to send the caterer its numbers.
-- Sales closed on schedule at midnight with **63 of the 100 tickets gone and 37 left**, and
-- `/events/christmas-party-2026/` started saying _"Ticket sales have closed."_ Nothing was
-- broken; the window had simply reached the date it was given.
--
-- **The club wants to sell the 37 rather than turn people away**, so sales now close when the
-- party starts: **Saturday 12 December 2026 at 19:30**. December is GMT, so that is `+00`.
--
-- ⚠️ **Anybody who buys after 5 December is not in the numbers the caterer was given.** That
-- was the whole reason for the early date, and accepting it is the club's decision. Whoever is
-- on the door finds late buyers at `/admin/events/christmas-party-2026/`, which lists every
-- purchase as it is made.
--
-- ---------------------------------------------------------------------------------------
-- Why it is guarded on the old value
-- ---------------------------------------------------------------------------------------
-- **In production the row already holds the new date**, so this `update` matches no row there
-- and is a no-op when `db push` applies it. Locally and on a fresh `db reset`, the row still
-- holds `20260914180000`'s date, so this moves it.
--
-- The guard also means **a migration merged late can never undo a later hand decision**. If
-- somebody moves the date again by hand before this deploys, the guard leaves that alone,
-- rather than silently putting 19:30 back.
--
-- **`sales_open_at` is not touched.** It was set by hand on 18 September 2026 under the
-- runbook's step 4, and opening sales stays a hand act rather than something a deploy does.

update store.socials
   set sales_close_at = timestamptz '2026-12-12 19:30+00'
 where slug = 'christmas-party-2026'
   and sales_close_at = timestamptz '2026-12-06 00:00+00';
