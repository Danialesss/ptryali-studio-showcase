-- One fixed season, no annual recurrence. All dates are Malaysian calendar dates.
alter table studio.policy
  add column booking_opens date not null default date '2027-02-01',
  add column first_session date not null default date '2027-02-11',
  add column last_session date not null default date '2027-03-14',
  add constraint season_order check (booking_opens <= first_session and first_session <= last_session);

-- Both availability and new holds use this private predicate.
create or replace function studio.calendar_day_allowed(p_day date, p_now timestamptz)
returns boolean language sql stable strict set search_path = '' as $$
  select exists (
    select from studio.policy
    where (p_now at time zone 'Asia/Kuala_Lumpur')::date >= booking_opens
      and p_day between first_session and last_session
      and p_day - (p_now at time zone 'Asia/Kuala_Lumpur')::date between 0 and 30
  )
$$;

create or replace function studio.guard_new_hold() returns trigger
language plpgsql set search_path = '' as $$
declare
  ts timestamptz := clock_timestamp();
begin
  if not studio.before_cutoff(new.starts_at, ts) then
    raise exception 'booking cutoff has passed' using errcode = '22023';
  end if;
  if not studio.calendar_day_allowed((new.starts_at at time zone 'Asia/Kuala_Lumpur')::date, ts) then
    raise exception 'outside booking season' using errcode = '22023';
  end if;
  return new;
end
$$;
