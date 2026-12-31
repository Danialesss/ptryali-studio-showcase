-- The checkout inventory and price snapshots stay linked to the original booking.
-- Each move releases its current inventory row and claims a new one atomically.
create table studio.booking_changes (
  booking_id uuid not null references studio.bookings,
  change_no integer not null check (change_no > 0),
  request_id uuid not null,
  from_slot uuid not null references studio.inventory,
  to_slot uuid not null unique references studio.inventory,
  from_price_sen integer not null check (from_price_sen > 0),
  to_price_sen integer not null check (to_price_sen > 0),
  to_room_name text not null,
  changed_by uuid not null references studio.dashboard_members,
  channel text not null check (channel in ('email','phone','text')),
  changed_at timestamptz not null default clock_timestamp(),
  management_exception boolean not null,
  primary key (booking_id,change_no),
  unique (booking_id,request_id),
  check (from_slot <> to_slot)
);
alter table studio.booking_changes enable row level security;
revoke all on studio.booking_changes from public,anon,authenticated,service_role;

create view studio.current_reservations with (security_invoker=true) as
select b.id,b.reference,b.request_id,b.deposit_sen,b.surcharge_sen,b.online_sen,
  i.id slot_id,i.room_id,i.starts_at,i.state,i.expires_at,
  coalesce(m.to_room_name,b.room_name) room_name,
  coalesce(m.to_price_sen,b.price_sen) price_sen,
  coalesce(m.change_no,0) revision
from studio.bookings b
left join lateral (
  select to_slot,to_room_name,to_price_sen,change_no from studio.booking_changes
  where booking_id=b.id order by change_no desc limit 1
) m on true
join studio.inventory i on i.id=coalesce(m.to_slot,b.id);
revoke all on studio.current_reservations from public,anon,authenticated,service_role;

create or replace function studio.dashboard_day(p_actor uuid,p_day date)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  level_name text;
  sessions jsonb;
begin
  select access_level into level_name from studio.dashboard_members
    where user_id=p_actor and active for share;
  if not found then raise exception 'Access denied' using errcode='42501'; end if;
  if p_day is null then raise exception 'Missing day' using errcode='22023'; end if;

  select coalesce(jsonb_agg(
    jsonb_build_object('reference',b.reference,'room',b.room_name,
      'start',to_char(b.starts_at at time zone 'Asia/Kuala_Lumpur','HH24:MI'),
      'name',g.full_name,'pax',g.pax)
    || case when level_name='owner' then jsonb_build_object(
      'priceSen',b.price_sen,'depositSen',b.deposit_sen,
      'quotedBalanceSen',greatest(0,b.price_sen-b.deposit_sen),
      'reviewSen',greatest(0,b.deposit_sen-b.price_sen),
      'revision',b.revision)
      else '{}'::jsonb end order by b.starts_at,b.room_name),'[]'::jsonb)
  into sessions
  from studio.current_reservations b join studio.guest_details g on g.booking_id=b.id
  where b.state='confirmed'
    and b.starts_at >= (p_day::timestamp at time zone 'Asia/Kuala_Lumpur')
    and b.starts_at < ((p_day+1)::timestamp at time zone 'Asia/Kuala_Lumpur');
  return jsonb_build_object('role',level_name,'sessions',sessions);
end $$;

create or replace function studio.hold_status(p_request uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('reference', b.reference, 'room', b.room_name,
    'start', to_char(b.starts_at at time zone 'Asia/Kuala_Lumpur','DD Mon YYYY HH24:MI'),
    'online', b.online_sen, 'balance', greatest(0,b.price_sen-b.deposit_sen),
    'fee', b.surcharge_sen,
    'seconds', case when b.state='held' then
      greatest(0, ceil(extract(epoch from b.expires_at-statement_timestamp()))) else 0 end)
  from studio.current_reservations b
  where b.request_id=p_request
$$;

create or replace function studio.cancel_customer_booking(p_reference uuid,p_actor uuid,p_channel text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  current_booking studio.current_reservations%rowtype;
begin
  perform from studio.cancellation_staff where user_id=p_actor and active for share;
  if not found then raise exception 'staff permission required' using errcode='42501'; end if;
  if p_channel is null or p_channel not in ('email','phone','text') then
    raise exception 'invalid contact channel' using errcode='22023';
  end if;

  -- Cancellation and rescheduling serialize on the same original booking row.
  perform from studio.bookings where reference=p_reference for update;
  if not found then raise exception 'booking not found' using errcode='22023'; end if;
  select * into strict current_booking from studio.current_reservations where reference=p_reference;
  if exists(select from studio.customer_cancellations where booking_id=current_booking.id) then
    return false;
  end if;
  perform from studio.rooms where id=current_booking.room_id for update;
  perform from studio.inventory where id=current_booking.slot_id and state='confirmed' for update;
  if not found then raise exception 'booking requires separate review' using errcode='22023'; end if;

  insert into studio.customer_cancellations(booking_id,cancelled_by,channel)
    values(current_booking.id,p_actor,p_channel);
  update studio.inventory set state='released' where id=current_booking.slot_id;
  return true;
end $$;

create function studio.require_reschedule_owner() returns uuid
language plpgsql set search_path = '' as $$
declare
  actor uuid := auth.uid();
begin
  perform from studio.dashboard_members where user_id=actor and active and access_level='owner' for share;
  if not found then raise exception 'Owner access required' using errcode='42501'; end if;
  return actor;
end $$;
revoke all on function studio.require_reschedule_owner() from public,anon,authenticated,service_role;

create function studio.move_needs_approval(p_revision integer,p_source timestamptz,p_now timestamptz)
returns boolean language sql immutable strict set search_path = '' as $$
  select p_revision>0 or p_source-p_now<interval '24 hours'
$$;
revoke all on function studio.move_needs_approval(integer,timestamptz,timestamptz)
  from public,anon,authenticated,service_role;

create function public.studio_staff_move_options(p_reference uuid,p_day date) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  b studio.current_reservations%rowtype;
  guests integer;
  rooms jsonb;
begin
  perform studio.require_reschedule_owner();
  select * into b from studio.current_reservations where reference=p_reference and state='confirmed';
  if not found then raise exception 'Booking is no longer confirmed' using errcode='22023'; end if;
  if p_day is null or not isfinite(p_day) then raise exception 'Invalid date' using errcode='22023'; end if;
  select pax into strict guests from studio.guest_details where booking_id=b.id;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',r.id,'name',case when r.id=b.room_id then b.room_name else r.name end,
    'priceSen',case when r.id=b.room_id then b.price_sen else p.price_sen end,
    'times',(select coalesce(jsonb_agg(to_char(s.starts_at at time zone 'Asia/Kuala_Lumpur','HH24:MI')
      order by s.starts_at),'[]'::jsonb) from studio.available_slots(r.id,p_day) s)
  ) order by r.name,r.id),'[]'::jsonb)
  into rooms from studio.rooms r
  join studio.packages p on p.room_id=r.id and p.active
  where r.active and r.capacity>=guests;
  return jsonb_build_object('rooms',rooms,'depositSen',b.deposit_sen,'revision',b.revision,
    'currentRoom',b.room_name,
    'currentStart',to_char(b.starts_at at time zone 'Asia/Kuala_Lumpur','DD Mon YYYY HH24:MI'),
    'approvalRequired',studio.move_needs_approval(b.revision,b.starts_at,clock_timestamp()));
end $$;

create function public.studio_staff_move(
  p_reference uuid,p_room uuid,p_start timestamptz,p_expected_price integer,
  p_expected_revision integer,p_request uuid,p_channel text,p_approved boolean
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := studio.require_reschedule_owner();
  b studio.current_reservations%rowtype;
  room_row studio.rooms%rowtype;
  move studio.booking_changes%rowtype;
  destination_id uuid;
  slot_start timestamptz;
  price integer;
  day date;
  checked_at timestamptz;
  approval_required boolean;
begin
  if p_room is null or p_start is null or not isfinite(p_start) or p_request is null
    or p_expected_price is null or p_expected_revision is null
    or p_channel is null or p_channel not in ('email','phone','text') then
    raise exception 'Invalid move' using errcode='22023';
  end if;
  perform from studio.bookings where reference=p_reference for update;
  if not found then raise exception 'Booking not found' using errcode='22023'; end if;
  select * into strict b from studio.current_reservations where reference=p_reference;

  select * into move from studio.booking_changes where booking_id=b.id and request_id=p_request;
  if found then
    if move.changed_by<>actor or move.change_no<>p_expected_revision+1 or move.to_price_sen<>p_expected_price
      or move.channel<>p_channel or (move.management_exception and p_approved is not true)
      or not exists(select from studio.inventory where id=move.to_slot and room_id=p_room and starts_at=p_start) then
      raise exception 'Request key already used' using errcode='22023';
    end if;
  else
    if b.state<>'confirmed' or b.revision<>p_expected_revision
      or (b.room_id=p_room and b.starts_at=p_start) then
      raise exception 'Booking changed or move has no effect' using errcode='22023';
    end if;

    -- Deterministic ordering prevents lock inversion for swaps and concurrent holds.
    perform from studio.rooms where id in (b.room_id,p_room) order by id for update;
    select * into room_row from studio.rooms where id=p_room and active;
    if not found or not exists (
      select from studio.guest_details where booking_id=b.id and pax<=room_row.capacity
    ) then raise exception 'Room unavailable or capacity exceeded' using errcode='22023'; end if;
    select price_sen into price from studio.packages where room_id=p_room and active for share;
    if not found then raise exception 'Room rate not available' using errcode='22023'; end if;
    if b.room_id=p_room then
      price := b.price_sen;
      room_row.name := b.room_name;
    end if;
    if price<>p_expected_price then raise exception 'Room price changed' using errcode='22023'; end if;

    perform from studio.policy for share;
    day := (p_start at time zone 'Asia/Kuala_Lumpur')::date;
    perform from studio.operating_windows where room_id=p_room and local_day=day for share;
    perform studio.expire_holds(p_room);
    checked_at := clock_timestamp();
    if not studio.before_cutoff(p_start,checked_at)
      or not exists(select from studio.candidates(p_room,day) where starts_at=p_start) then
      raise exception 'Session is outside available booking hours' using errcode='22023';
    end if;

    approval_required := studio.move_needs_approval(b.revision,b.starts_at,checked_at);
    if approval_required and p_approved is not true then
      raise exception 'Management approval required for this change' using errcode='P0001';
    end if;

    -- The exclusion constraint is the final availability check, including cleaning.
    update studio.inventory set state='released' where id=b.slot_id and state='confirmed';
    if not found then raise exception 'Booking is no longer confirmed' using errcode='22023'; end if;
    insert into studio.inventory(room_id,state,starts_at,occupied_until,expires_at)
      values(p_room,'confirmed',p_start,p_start+interval '40 minutes',checked_at)
      returning id into destination_id;
    insert into studio.booking_changes(booking_id,change_no,request_id,from_slot,to_slot,
      from_price_sen,to_price_sen,to_room_name,changed_by,channel,management_exception)
      values(b.id,b.revision+1,p_request,b.slot_id,destination_id,b.price_sen,price,
        room_row.name,actor,p_channel,approval_required) returning * into move;
  end if;

  select starts_at into strict slot_start from studio.inventory where id=move.to_slot;
  return jsonb_build_object('room',move.to_room_name,
    'date',(slot_start at time zone 'Asia/Kuala_Lumpur')::date,
    'time',to_char(slot_start at time zone 'Asia/Kuala_Lumpur','HH24:MI'),
    'priceSen',move.to_price_sen,'depositSen',b.deposit_sen,
    'balanceSen',greatest(0,move.to_price_sen-b.deposit_sen),
    'reviewSen',greatest(0,b.deposit_sen-move.to_price_sen),'revision',move.change_no);
end $$;

revoke all on function public.studio_staff_move_options(uuid,date),
  public.studio_staff_move(uuid,uuid,timestamptz,integer,integer,uuid,text,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.studio_staff_move_options(uuid,date),
  public.studio_staff_move(uuid,uuid,timestamptz,integer,integer,uuid,text,boolean) to authenticated;
