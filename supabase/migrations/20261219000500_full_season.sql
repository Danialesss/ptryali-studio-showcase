-- Browse the whole season. The opening date gates writes, never the calendar.
create or replace function studio.calendar_day_allowed(p_day date, p_now timestamptz)
returns boolean language sql stable strict set search_path = '' as $$
  select exists (select from studio.policy
    where p_day between first_session and last_session
      and p_day >= (p_now at time zone 'Asia/Kuala_Lumpur')::date)
$$;

create function studio.holds_open(p_day date, p_now timestamptz)
returns boolean language sql stable strict set search_path = '' as $$
  select studio.calendar_day_allowed(p_day,p_now) and exists (
    select from studio.policy where (p_now at time zone 'Asia/Kuala_Lumpur')::date >= booking_opens)
$$;
revoke execute on function studio.holds_open(date,timestamptz) from public,anon,authenticated,service_role;

create or replace function studio.guard_new_hold() returns trigger
language plpgsql set search_path = '' as $$
declare ts timestamptz := clock_timestamp();
begin
  if not studio.before_cutoff(new.starts_at, ts) then
    raise exception 'booking cutoff has passed' using errcode = '22023';
  end if;
  if not studio.holds_open((new.starts_at at time zone 'Asia/Kuala_Lumpur')::date, ts) then
    raise exception 'bookings closed' using errcode = '22023';
  end if;
  return new;
end
$$;

-- A package is just the room's single rate. Preserve old inactive prices and quotes.
create unique index one_current_rate on studio.packages(room_id) where active;
alter table studio.rooms add column capacity integer not null default 20 check (capacity > 0),
  add column theme text;

create table studio.guest_details (
  booking_id uuid primary key references studio.bookings,
  full_name text not null,
  pax integer not null,
  capacity_snapshot integer not null check (pax between 1 and capacity_snapshot),
  phone text not null,
  email text not null,
  notes text
);
alter table studio.guest_details enable row level security;
revoke all on studio.guest_details from public,anon,authenticated,service_role;

-- Existing hold logic still locks the room and snapshots the authoritative rate.
-- Restrict it to this wrapper so capacity and details cannot be bypassed.
alter function studio.create_hold(uuid,uuid,uuid,timestamptz,uuid,boolean,text,integer)
  rename to reserve_internal;
revoke execute on function studio.reserve_internal(uuid,uuid,uuid,timestamptz,uuid,boolean,text,integer)
  from public,anon,authenticated,service_role;

create function studio.create_hold(
  p_request uuid,p_room uuid,p_package uuid,p_start timestamptz,p_terms uuid,
  p_accepted boolean,p_method text,p_expected_price integer,
  p_name text,p_pax integer,p_phone text,p_email text,p_notes text default null
) returns uuid language plpgsql security definer set search_path = '' as $$
declare
  reservation uuid;
  maximum integer;
  previous studio.guest_details%rowtype;
begin
  p_name := btrim(p_name);
  p_phone := btrim(p_phone);
  p_email := btrim(p_email);
  p_notes := nullif(btrim(p_notes),'');
  if p_name is null or p_name !~ '[^[:space:]]' or p_name ~ '[[:cntrl:]]'
    or p_phone is null or p_phone !~ '[0-9]' or p_phone !~ '^[+0-9 ().-]+$'
    or p_email is null or p_email !~ '^[^@[:space:]]+@[^@[:space:]]+[.][^@[:space:]]+$'
    or p_pax is null or p_pax < 1 then
    raise exception 'invalid guest details' using errcode='22023';
  end if;
  reservation := studio.reserve_internal(p_request,p_room,p_package,p_start,p_terms,
    p_accepted,p_method,p_expected_price);
  select * into previous from studio.guest_details where booking_id=reservation;
  if found then
    if row(previous.full_name,previous.pax,previous.phone,previous.email,previous.notes)
        is distinct from row(p_name,p_pax,p_phone,p_email,p_notes) then
      raise exception 'guest details differ on retry' using errcode='22023';
    end if;
    return reservation;
  end if;
  select capacity into maximum from studio.rooms where id=p_room;
  if p_pax > maximum then
    raise exception 'room capacity exceeded' using errcode='22023';
  end if;
  insert into studio.guest_details values (reservation,p_name,p_pax,maximum,p_phone,p_email,p_notes);
  return reservation;
end
$$;
revoke execute on function studio.create_hold(uuid,uuid,uuid,timestamptz,uuid,boolean,text,integer,text,integer,text,text,text)
  from public,anon,authenticated;
grant execute on function studio.create_hold(uuid,uuid,uuid,timestamptz,uuid,boolean,text,integer,text,integer,text,text,text)
  to service_role;
