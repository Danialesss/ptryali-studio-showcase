-- Prices and deposits already issued remain immutable, including holds during the upgrade.
alter table studio.bookings
  add column additional_pax integer not null default 0 check (additional_pax>=0),
  add column pax_surcharge_sen integer not null default 0,
  add constraint booking_pax_charge check (
    pax_surcharge_sen=additional_pax::bigint*1000 and pax_surcharge_sen<price_sen);

create or replace function studio.reserve_internal(
  p_request uuid, p_room uuid, p_package uuid, p_start timestamptz,
  p_terms uuid, p_accepted boolean, p_method text, p_expected_price integer, p_pax integer
) returns uuid language plpgsql security definer set search_path = '' as $$
declare
  room_label text;
  pkg studio.packages%rowtype;
  cfg studio.policy%rowtype;
  prior studio.bookings%rowtype;
  amounts record;
  reservation uuid;
  ts timestamptz;
  v_day date;
  additional integer := greatest(0,p_pax-8);
  total bigint;
begin
  if p_accepted is not true or p_request is null or p_start is null or not isfinite(p_start)
    or p_method is null or p_method not in ('fpx','qr') then
    raise exception 'invalid request or terms not accepted' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_request::text, 0));
  select * into prior from studio.bookings where request_id = p_request;
  if found then
    if row(prior.room_id, prior.package_id, prior.method, prior.terms_id, prior.price_sen-prior.pax_surcharge_sen)
         is distinct from row(p_room, p_package, p_method, p_terms, p_expected_price)
       or not exists (select from studio.inventory where id = prior.id and starts_at = p_start) then
      raise exception 'request key already used' using errcode = '22023';
    end if;
    perform studio.expire_holds(p_room);
    return prior.id;
  end if;

  select name into room_label from studio.rooms where id = p_room and active for update;
  if not found then raise exception 'room unavailable' using errcode = '22023'; end if;
  select * into pkg from studio.packages where id = p_package and room_id = p_room and active for share;
  if not found or p_expected_price is distinct from pkg.price_sen then
    raise exception 'invalid package or stale price' using errcode = '22023';
  end if;
  select * into cfg from studio.policy for share;
  if not found or cfg.terms_id is distinct from p_terms then
    raise exception 'no current policy or terms changed' using errcode = '22023';
  end if;
  if p_pax > (select capacity from studio.rooms where id=p_room) then
    raise exception 'room capacity exceeded' using errcode='22023';
  end if;
  total := pkg.price_sen + additional::bigint*1000;
  if total>2147483647 then
    raise exception 'booking total out of range' using errcode='22023';
  end if;
  select * into amounts from studio.quote(total::integer, p_method);
  if amounts.surcharge is null then raise exception 'channel unavailable' using errcode = '22023'; end if;

  v_day := (p_start at time zone 'Asia/Kuala_Lumpur')::date;
  perform from studio.operating_windows w
    where w.room_id = p_room and w.local_day = v_day for share;
  if not exists (select from studio.candidates(p_room, v_day) where starts_at = p_start) then
    raise exception 'outside schedule' using errcode = '22023';
  end if;
  perform studio.expire_holds(p_room);
  ts := clock_timestamp();
  if p_start <= ts then raise exception 'session already started' using errcode = '22023'; end if;

  -- The exclusion constraint is final authority, including cleaning and staff blocks.
  -- A conflict (23P01) aborts this entire request, including the quote.
  insert into studio.inventory (room_id,state,starts_at,occupied_until,expires_at)
    values (p_room,'held',p_start,p_start + interval '40 minutes',
            least(p_start, ts + make_interval(secs => cfg.hold_seconds)))
    returning id into reservation;
  insert into studio.bookings (id,request_id,room_id,package_id,room_name,package_name,
      terms_id,accepted_at,method,price_sen,deposit_sen,surcharge_sen,additional_pax,pax_surcharge_sen)
    values (reservation,p_request,p_room,p_package,room_label,pkg.name,
      p_terms,ts,p_method,total,amounts.deposit,amounts.surcharge,additional,additional::bigint*1000);
  return reservation;
end
$$;

revoke all on function studio.reserve_internal(uuid,uuid,uuid,timestamptz,uuid,boolean,text,integer,integer)
  from public,anon,authenticated,service_role;

create or replace function studio.create_hold(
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
    p_accepted,p_method,p_expected_price,p_pax);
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

create or replace function studio.reserve_internal(
  p_request uuid,p_room uuid,p_package uuid,p_start timestamptz,p_terms uuid,
  p_accepted boolean,p_method text,p_expected_price integer
) returns uuid language sql security definer set search_path='' as $$
  select studio.reserve_internal(p_request,p_room,p_package,p_start,p_terms,
    p_accepted,p_method,p_expected_price,1)
$$;

-- A change of room uses the destination's base rate and the original pax charge.
create or replace function studio.move_reservation(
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
  price bigint;
  pax_charge integer;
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
    else
      select pax_surcharge_sen into strict pax_charge from studio.bookings where id=b.id;
      price := price+pax_charge;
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

create or replace function public.studio_staff_move_options(p_reference uuid,p_day date) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  b studio.current_reservations%rowtype;
  guests integer;
  pax_charge integer;
  rooms jsonb;
begin
  perform studio.require_reschedule_owner();
  select * into b from studio.current_reservations where reference=p_reference and state='confirmed';
  if not found then raise exception 'Booking is no longer confirmed' using errcode='22023'; end if;
  if p_day is null or not isfinite(p_day) then raise exception 'Invalid date' using errcode='22023'; end if;
  select g.pax,original.pax_surcharge_sen into strict guests,pax_charge
    from studio.guest_details g join studio.bookings original on original.id=g.booking_id where g.booking_id=b.id;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',r.id,'name',case when r.id=b.room_id then b.room_name else r.name end,
    'priceSen',case when r.id=b.room_id then b.price_sen else p.price_sen::bigint+pax_charge end,
    'times',(select coalesce(jsonb_agg(to_char(s.starts_at at time zone 'Asia/Kuala_Lumpur','HH24:MI')
      order by s.starts_at),'[]'::jsonb) from studio.available_slots(r.id,p_day) s)
  ) order by r.name,r.id),'[]'::jsonb)
  into rooms from studio.rooms r
  join studio.packages p on p.room_id=r.id and p.active
  where r.active and r.capacity>=guests
    and (r.id=b.room_id or p.price_sen::bigint+pax_charge<=2147483647);
  return jsonb_build_object('rooms',rooms,'depositSen',b.deposit_sen,'revision',b.revision,
    'currentRoom',b.room_name,'studioPaidSen',studio.studio_paid(b.id),
    'currentStart',to_char(b.starts_at at time zone 'Asia/Kuala_Lumpur','DD Mon YYYY HH24:MI'),
    'approvalRequired',studio.move_needs_approval(b.revision,b.starts_at,clock_timestamp()));
end $$;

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
      'additionalPax',original.additional_pax,'paxSurchargeSen',original.pax_surcharge_sen,
      'quotedBalanceSen',greatest(0,b.price_sen-b.deposit_sen),
      'studioPaidSen',paid.total,
      'balanceDueSen',greatest(0,b.price_sen-b.deposit_sen-paid.total),
      'reviewSen',greatest(0,b.deposit_sen+paid.total-b.price_sen),
      'paymentReview',coalesce(m.studio_paid_sen>0,false),
      'studioPayments',coalesce(paid.entries,'[]'::jsonb),
      'revision',b.revision)
      else '{}'::jsonb end order by b.starts_at,b.room_name),'[]'::jsonb)
  into sessions
  from studio.current_reservations b join studio.guest_details g on g.booking_id=b.id
  join studio.bookings original on original.id=b.id
  left join studio.booking_changes m on m.booking_id=b.id and m.change_no=b.revision
  left join lateral (
    select coalesce(sum(p.amount_sen),0) total,
      jsonb_agg(studio.studio_payment_entry(p) order by p.recorded_at,p.request_id) entries
    from studio.studio_payments p where p.booking_id=b.id and level_name='owner'
  ) paid on true
  where b.state='confirmed'
    and b.starts_at >= (p_day::timestamp at time zone 'Asia/Kuala_Lumpur')
    and b.starts_at < ((p_day+1)::timestamp at time zone 'Asia/Kuala_Lumpur');
  return jsonb_build_object('role',level_name,'sessions',sessions);
end $$;

create or replace function studio.hold_status(p_request uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('reference', b.reference, 'room', b.room_name,
    'start', to_char(b.starts_at at time zone 'Asia/Kuala_Lumpur','DD Mon YYYY HH24:MI'),
    'online', b.online_sen, 'balance', greatest(0,b.price_sen-b.deposit_sen-studio.studio_paid(b.id)),
    'fee',b.surcharge_sen,'price',b.price_sen,'deposit',b.deposit_sen,
    'pax',g.pax,'additionalPax',original.additional_pax,'paxSurcharge',original.pax_surcharge_sen,
    'seconds', case when b.state='held' then
      greatest(0, ceil(extract(epoch from b.expires_at-statement_timestamp()))) else 0 end)
  from studio.current_reservations b
  join studio.bookings original on original.id=b.id
  left join studio.guest_details g on g.booking_id=b.id
  where b.request_id=p_request
$$;

create or replace function studio.sandbox_claim_email(p_daily integer) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  now_at timestamptz := clock_timestamp();
  chosen studio.sandbox_email_jobs%rowtype;
  daily_used integer;
  customer_limit integer;
  summary_today uuid;
  snapshot jsonb;
begin
  if p_daily is null or p_daily not between 1 and 100 then
    raise exception 'Invalid sandbox email limit' using errcode='22023';
  end if;
  perform pg_advisory_xact_lock(184091,509);
  if exists(select from studio.sandbox_email_jobs where state='queued' and lease_until>now_at) then return null; end if;

  update studio.sandbox_email_jobs j set state=case when r.state='released' and j.attempts=0 then 'skipped' else 'review' end,
    reason=case when r.state='released' then 'booking-cancelled' when r.starts_at<=now_at then 'session-started' else 'booking-changed' end,
    claim=null,lease_until=null
  from studio.current_reservations r where j.booking_id=r.id and j.state='queued'
    and (r.state<>'confirmed' or r.starts_at<=now_at or (j.revision is not null and r.revision<>j.revision));

  update studio.sandbox_email_jobs set state='review',reason='delivery-unverified',claim=null,lease_until=null
  where state='queued' and (attempts>=4 or first_attempt_at<=now_at-interval '23 hours');

  select count(*) into daily_used from studio.sandbox_email_attempts where started_at>now_at-interval '24 hours';
  if daily_used>=p_daily or (select count(*) from studio.sandbox_email_attempts
      where started_at>now_at-interval '31 days')>=3000 then return null; end if;
  select j.id into summary_today from studio.sandbox_email_jobs j join studio.sandbox_email_attempts a on a.job_id=j.id
  where j.summary_day is not null and a.started_at>=date_trunc('day',now_at,'Asia/Kuala_Lumpur')
  order by a.started_at desc,a.id desc limit 1;
  customer_limit:=case when summary_today is null then p_daily-1 else p_daily end;

  select j.* into chosen from studio.sandbox_email_jobs j left join studio.current_reservations r on r.id=j.booking_id
  where j.state='queued' and j.next_attempt_at<=now_at and (
    (j.summary_day is not null and (summary_today is null or j.id=summary_today))
    or (j.booking_id is not null and daily_used<customer_limit))
  order by (j.summary_day is null),j.summary_day,r.starts_at,j.queued_at,j.id limit 1 for update of j;
  if not found then return null; end if;
  update studio.sandbox_email_jobs set claim=gen_random_uuid(),lease_until=now_at+interval '2 minutes'
    where id=chosen.id returning * into chosen;

  if chosen.booking_id is not null then
    select jsonb_build_object('reference',r.reference,'room',r.room_name,'start',r.starts_at,'revision',r.revision,
      'priceSen',r.price_sen,'depositSen',r.deposit_sen,'surchargeSen',r.surcharge_sen,
      'balanceSen',greatest(0,r.price_sen-r.deposit_sen-studio.studio_paid(r.id)),
      'additionalPax',b.additional_pax,'paxSurchargeSen',b.pax_surcharge_sen,
      'method',b.method,'fullName',g.full_name,'pax',g.pax,'email',g.email,'acceptedPolicy',terms.content)
    into snapshot from studio.current_reservations r join studio.guest_details g on g.booking_id=r.id
    join studio.bookings b on b.id=r.id join studio.terms_versions terms on terms.id=b.terms_id
    where r.id=chosen.booking_id;
  elsif chosen.payload is null then
    select coalesce(jsonb_agg(jsonb_build_object('reference',r.reference,'guest',g.full_name,'room',r.room_name,
      'start',r.starts_at,'pax',g.pax,'priceSen',r.price_sen,
      'additionalPax',b.additional_pax,'paxSurchargeSen',b.pax_surcharge_sen,'state',r.state,'onlineSen',r.online_sen,'method',b.method,
      'depositSen',r.deposit_sen,'surchargeSen',r.surcharge_sen,'email',g.email,'phone',g.phone,
      'balanceSen',greatest(0,r.price_sen-r.deposit_sen-studio.studio_paid(r.id))) order by r.starts_at,r.reference),'[]'::jsonb)
    into snapshot from studio.sandbox_transactions t join studio.current_reservations r on r.id=t.booking_id
    join studio.guest_details g on g.booking_id=r.id
    join studio.bookings b on b.id=r.id
    where t.outcome='confirmed' and t.verified_at>=chosen.summary_day::timestamp at time zone 'Asia/Kuala_Lumpur'
      and t.verified_at<(chosen.summary_day+1)::timestamp at time zone 'Asia/Kuala_Lumpur';
  end if;
  return jsonb_build_object('id',chosen.id,'token',chosen.claim,'summaryDay',chosen.summary_day,
    'snapshot',snapshot,'payload',chosen.payload);
end $$;
