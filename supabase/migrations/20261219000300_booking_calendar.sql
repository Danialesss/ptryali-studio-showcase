-- PtyraliStudio schedules. ISO weekdays are Monday=1 through Sunday=7.
-- The room lock used by create_hold also serializes updates of this weekly pattern.
alter table studio.rooms add column open_weekdays smallint[] not null
  default array[1,2,3,4,5,6,7]::smallint[]
  check (open_weekdays <@ array[1,2,3,4,5,6,7]::smallint[]);

alter table studio.policy alter column hold_seconds set default 600;
alter table studio.policy add constraint ten_minute_hold check (hold_seconds = 600);

-- Calendar days in Malaysia including the local date 30 days from today.
-- Both bounds use the Malaysian calendar, independently of the server timezone.
create function studio.calendar_day_allowed(p_day date, p_now timestamptz)
returns boolean language sql immutable strict set search_path = '' as $$
  select p_day - (p_now at time zone 'Asia/Kuala_Lumpur')::date between 0 and 30
$$;
revoke execute on function studio.calendar_day_allowed(date,timestamptz)
  from public, anon, authenticated, service_role;

-- Exact cutoff is inclusive. This applies to new holds, never to a replay,
-- an existing hold being confirmed, a block, or an expiration.
create function studio.before_cutoff(p_start timestamptz, p_now timestamptz)
returns boolean language sql immutable strict set search_path = '' as $$
  select p_start - p_now >= interval '30 minutes'
$$;
revoke execute on function studio.before_cutoff(timestamptz,timestamptz)
  from public, anon, authenticated, service_role;

-- Recheck on insertion after any wait for the room or pricing locks.
create function studio.guard_new_hold() returns trigger
language plpgsql set search_path = '' as $$
begin
  if not studio.before_cutoff(new.starts_at, clock_timestamp()) then
    raise exception 'booking cutoff has passed' using errcode = '22023';
  end if;
  return new;
end
$$;
revoke execute on function studio.guard_new_hold() from public, anon, authenticated, service_role;
create trigger validate_booking_deadline before insert on studio.inventory
  for each row when (new.state = 'held') execute function studio.guard_new_hold();

-- Both available_slots and create_hold use candidates. The latter calls it
-- after locking the room, then checks the exact start against clock_timestamp().
-- A dated subset replaces the usual windows. For a whole-day closure use
-- block_room, so that protected reservations cannot be silently displaced.
create or replace function studio.candidates(p_room uuid, p_day date)
returns table(starts_at timestamptz)
language sql stable set search_path = '' as $$
  with overrides as (
    select opens, closes from studio.operating_windows
    where room_id = p_room and local_day = p_day
  ), schedule as (
    select opens, closes from overrides
    union all
    select * from (values
      (time '09:00', time '13:00'),
      (time '14:30', time '18:00'),
      (time '20:00', time '23:00')
    ) as regular(opens, closes)
    where not exists (select from overrides)
  )
  select s at time zone 'Asia/Kuala_Lumpur'
  from studio.rooms r cross join schedule w
  cross join lateral generate_series(
    p_day + w.opens, p_day + w.closes - interval '40 minutes',
    interval '40 minutes') as s
  where r.id = p_room and r.active
    and extract(isodow from p_day)::smallint = any(r.open_weekdays)
    and studio.calendar_day_allowed(p_day,statement_timestamp())
    and studio.before_cutoff(s at time zone 'Asia/Kuala_Lumpur', statement_timestamp())
$$;
