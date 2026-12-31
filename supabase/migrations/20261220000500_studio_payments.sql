-- Money collected in person is separate from the immutable checkout quote.
create table studio.studio_payments (
  booking_id uuid not null references studio.bookings,
  request_id uuid not null,
  amount_sen integer not null check (amount_sen>0),
  method text not null check (char_length(method) between 1 and 40 and method=btrim(method) and method !~ '[[:cntrl:]]'),
  recorded_at timestamptz not null default clock_timestamp(),
  recorded_by uuid not null references studio.dashboard_members,
  revision integer not null check (revision>=0),
  paid_before_sen bigint not null check (paid_before_sen>=0),
  balance_before_sen bigint not null check (balance_before_sen>=amount_sen),
  primary key (booking_id,request_id)
);
alter table studio.studio_payments enable row level security;
revoke all on studio.studio_payments from public,anon,authenticated,service_role;

alter table studio.booking_changes add column studio_paid_sen bigint not null default 0 check (studio_paid_sen>=0);

create function studio.studio_paid(p_booking uuid) returns bigint
language sql stable set search_path = '' as $$
  select coalesce(sum(amount_sen),0) from studio.studio_payments where booking_id=p_booking
$$;

create function studio.studio_payment_entry(p studio.studio_payments) returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_build_object('id',p.request_id,'amountSen',p.amount_sen,'method',p.method,'recordedAt',p.recorded_at)
$$;

revoke all on function studio.studio_paid(uuid),studio.studio_payment_entry(studio.studio_payments)
  from public,anon,authenticated,service_role;

create function public.studio_staff_record_payment(
  p_reference uuid,p_amount_sen integer,p_method text,p_expected_revision integer,
  p_expected_paid_sen bigint,p_request uuid
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := studio.require_reschedule_owner();
  target uuid;
  b studio.current_reservations%rowtype;
  entry studio.studio_payments%rowtype;
  total bigint;
  due bigint;
  method_label text := btrim(p_method);
begin
  if p_amount_sen is null or p_amount_sen<1 or p_request is null
    or method_label is null or char_length(method_label) not between 1 and 40
    or method_label ~ '[[:cntrl:]]'
    or p_expected_revision is null or p_expected_paid_sen is null then
    raise exception 'Invalid studio payment' using errcode='22023';
  end if;
  select id into target from studio.bookings where reference=p_reference for update;
  if not found then raise exception 'Booking not found' using errcode='22023'; end if;

  select * into entry from studio.studio_payments where booking_id=target and request_id=p_request;
  if found then
    if entry.recorded_by<>actor or entry.amount_sen<>p_amount_sen or entry.method<>method_label
      or entry.revision<>p_expected_revision or entry.paid_before_sen<>p_expected_paid_sen then
      raise exception 'Request key already used' using errcode='22023';
    end if;
  else
    select * into strict b from studio.current_reservations where id=target;
    total := studio.studio_paid(target);
    if b.state<>'confirmed' or b.revision<>p_expected_revision or total<>p_expected_paid_sen then
      raise exception 'Booking or payments changed' using errcode='P0409';
    end if;
    due := greatest(0,b.price_sen-b.deposit_sen-total);
    if p_amount_sen>due then
      raise exception 'Payment is more than the remaining balance' using errcode='22023';
    end if;
    insert into studio.studio_payments(booking_id,request_id,amount_sen,method,recorded_by,
      revision,paid_before_sen,balance_before_sen)
    values(target,p_request,p_amount_sen,method_label,actor,b.revision,total,due)
    returning * into entry;
  end if;
  return jsonb_build_object('payment',studio.studio_payment_entry(entry),
    'studioPaidSen',entry.paid_before_sen+entry.amount_sen,
    'balanceDueSen',entry.balance_before_sen-entry.amount_sen);
end $$;

-- Preserve the existing move logic, but remove the public path that could skip the payment check.
alter function public.studio_staff_move(uuid,uuid,timestamptz,integer,integer,uuid,text,boolean) set schema studio;
alter function studio.studio_staff_move(uuid,uuid,timestamptz,integer,integer,uuid,text,boolean) rename to move_reservation;
revoke all on function studio.move_reservation(uuid,uuid,timestamptz,integer,integer,uuid,text,boolean)
  from public,anon,authenticated,service_role;

create function public.studio_staff_move(
  p_reference uuid,p_room uuid,p_start timestamptz,p_expected_price integer,
  p_expected_revision integer,p_request uuid,p_channel text,p_approved boolean,
  p_expected_paid_sen bigint,p_payment_acknowledged boolean
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  target uuid;
  previous studio.booking_changes%rowtype;
  total bigint;
  receipt jsonb;
  difference bigint;
begin
  perform studio.require_reschedule_owner();
  select id into target from studio.bookings where reference=p_reference for update;
  if not found then raise exception 'Booking not found' using errcode='22023'; end if;
  select * into previous from studio.booking_changes where booking_id=target and request_id=p_request;
  total := case when previous.request_id is null then studio.studio_paid(target) else previous.studio_paid_sen end;
  if total is distinct from p_expected_paid_sen then
    raise exception 'Studio payments changed' using errcode='P0409';
  end if;
  if total>0 and p_payment_acknowledged is not true then
    raise exception 'Review studio payments before moving this booking' using errcode='P0401';
  end if;
  receipt := studio.move_reservation(p_reference,p_room,p_start,p_expected_price,p_expected_revision,
    p_request,p_channel,p_approved);
  if previous.request_id is null then
    update studio.booking_changes set studio_paid_sen=total where booking_id=target and request_id=p_request;
  end if;
  difference := (receipt->>'priceSen')::bigint-(receipt->>'depositSen')::bigint-total;
  return receipt || jsonb_build_object('studioPaidSen',total,'paymentReview',total>0,
    'balanceSen',greatest(0,difference),'reviewSen',greatest(0,-difference));
end $$;

create or replace function public.studio_staff_move_options(p_reference uuid,p_day date) returns jsonb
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
    'fee', b.surcharge_sen,
    'seconds', case when b.state='held' then
      greatest(0, ceil(extract(epoch from b.expires_at-statement_timestamp()))) else 0 end)
  from studio.current_reservations b
  where b.request_id=p_request
$$;

revoke all on function public.studio_staff_record_payment(uuid,integer,text,integer,bigint,uuid),
  public.studio_staff_move(uuid,uuid,timestamptz,integer,integer,uuid,text,boolean,bigint,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.studio_staff_record_payment(uuid,integer,text,integer,bigint,uuid),
  public.studio_staff_move(uuid,uuid,timestamptz,integer,integer,uuid,text,boolean,bigint,boolean)
  to authenticated;
