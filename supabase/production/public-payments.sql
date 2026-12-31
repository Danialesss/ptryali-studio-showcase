-- Customer deposit ledger. Keep separate from the sandbox and private rehearsal.
create table studio.public_bills (
  booking_id uuid primary key references studio.bookings,
  bill_code text unique check (bill_code ~ '^[A-Za-z0-9]{6,32}$'),
  allow_fpx_alternative boolean not null default false,
  requested_at timestamptz not null default clock_timestamp(),
  lookup_after timestamptz not null default '-infinity'
);

create table studio.public_transactions (
  invoice text primary key check (invoice ~ '^[A-Za-z0-9_-]{1,96}$'),
  booking_id uuid not null references studio.public_bills,
  amount_sen integer not null check (amount_sen >= 0),
  channel text not null check (length(channel) between 1 and 40),
  currency text not null check (currency ~ '^[A-Z]{3}$'),
  outcome text not null check (outcome in ('confirmed','expired-hold','duplicate-payment','quote-mismatch')),
  verified_at timestamptz not null default clock_timestamp()
);
create unique index public_one_confirmation on studio.public_transactions(booking_id) where outcome='confirmed';
create index public_booking_transactions on studio.public_transactions(booking_id);

-- The scheduled production sender will consume this outbox. This migration never sends mail.
create table studio.public_confirmation_jobs (
  booking_id uuid primary key references studio.bookings,
  queued_at timestamptz not null default clock_timestamp()
);

alter table studio.public_bills enable row level security;
alter table studio.public_transactions enable row level security;
alter table studio.public_confirmation_jobs enable row level security;
revoke all on studio.public_bills,studio.public_transactions,studio.public_confirmation_jobs
  from public,anon,authenticated,service_role;

create function studio.public_payment_status(p_request uuid) returns jsonb
language sql stable security definer set search_path='' as $$
  select studio.hold_status(b.request_id) || jsonb_build_object(
    'method',coalesce((select case t.channel when 'FPX B2C' then 'fpx' when 'DuitNow QR' then 'qr' end
      from studio.public_transactions t where t.booking_id=b.id and t.outcome='confirmed'),b.method),
    'state',case
      when r.state='released' then 'cancelled'
      when r.state='confirmed' and exists(select from studio.public_transactions t
        where t.booking_id=b.id and t.outcome='confirmed') then 'confirmed'
      when exists(select from studio.public_transactions t where t.booking_id=b.id) then 'review'
      when r.state<>'held' or r.expires_at<=statement_timestamp() then 'expired'
      when s.bill_code is not null then 'pending'
      when s.booking_id is not null then 'creating'
      else 'held' end,
    'canPay',r.state='held' and r.expires_at>statement_timestamp() and s.bill_code is not null
      and not exists(select from studio.public_transactions t where t.booking_id=b.id))
  from studio.bookings b join studio.current_reservations r using(id)
  left join studio.public_bills s on s.booking_id=b.id where b.request_id=p_request
$$;

-- Persist a single claim before network I/O. A lost response must never auto-create a second bill.
create function studio.public_claim_bill(p_request uuid,p_allow_fpx boolean default false) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  b studio.bookings%rowtype;
  i studio.inventory%rowtype;
  claimed boolean;
begin
  select * into b from studio.bookings where request_id=p_request and method in ('fpx','qr') for update;
  if not found then return null; end if;
  perform from studio.rooms where id=b.room_id for update;
  select * into strict i from studio.inventory where id=b.id;
  if i.state<>'held' or i.expires_at<=clock_timestamp() or b.online_sen not between 101 and 2147483647
    or not studio.holds_open((i.starts_at at time zone 'Asia/Kuala_Lumpur')::date,clock_timestamp())
    or exists(select from studio.public_transactions t where t.booking_id=b.id) then return null; end if;
  insert into studio.public_bills(booking_id,allow_fpx_alternative)
    values(b.id,b.method='qr' and p_allow_fpx is true) on conflict do nothing;
  claimed:=found;
  return jsonb_build_object('order',b.reference,'amount',b.online_sen,'method',b.method,'expires',
    to_char(i.expires_at at time zone 'Asia/Kuala_Lumpur','DD-MM-YYYY HH24:MI:SS'),
    'claimed',claimed,'bill',(select bill_code from studio.public_bills where booking_id=b.id));
end $$;

create function studio.public_attach_bill(p_order uuid,p_bill text) returns boolean
language plpgsql security definer set search_path='' as $$
begin
  if p_bill is null then return false; end if;
  update studio.public_bills s set bill_code=p_bill from studio.bookings b
    where b.reference=p_order and b.id=s.booking_id and (s.bill_code is null or s.bill_code=p_bill);
  return found;
end $$;

-- Lookup credentials are selected from the database, never from the browser return URL.
create function studio.public_payment_lookup(p_request uuid,p_order uuid,p_bill text) returns jsonb
language sql security definer set search_path='' as $$
  update studio.public_bills s set lookup_after=clock_timestamp()+interval '5 seconds'
  from studio.bookings b where s.booking_id=b.id and s.bill_code is not null
    and ((p_request is not null and b.request_id=p_request and s.lookup_after<=clock_timestamp()
        and not exists(select from studio.public_transactions t where t.booking_id=b.id and t.outcome='confirmed'))
      or (p_request is null and b.reference=p_order and s.bill_code=p_bill))
  returning jsonb_build_object('order',b.reference,'bill',s.bill_code)
$$;

-- Only the server calls this after an authenticated provider lookup.
create function studio.public_record_payment(p_order uuid,p_bill text,p_transactions jsonb) returns void
language plpgsql security definer set search_path='' as $$
declare
  b studio.bookings%rowtype;
  i studio.inventory%rowtype;
  tx record;
  result text;
  allow_fpx boolean;
begin
  select book.* into b from studio.bookings book join studio.public_bills s on s.booking_id=book.id
    where book.reference=p_order and s.bill_code=p_bill for update of book;
  if not found then return; end if;
  select allow_fpx_alternative into strict allow_fpx from studio.public_bills where booking_id=b.id;
  perform from studio.rooms where id=b.room_id for update;
  select * into strict i from studio.inventory where id=b.id for update;
  for tx in select * from jsonb_to_recordset(p_transactions) as t(invoice text,amount integer,channel text,currency text) loop
    result:=case
      when tx.amount<>b.online_sen or tx.currency<>'MYR' or not (
        (tx.channel='FPX B2C' and (b.method='fpx' or allow_fpx))
        or (tx.channel='DuitNow QR' and b.method='qr')) then 'quote-mismatch'
      when jsonb_array_length(p_transactions)>1 or exists(select from studio.public_transactions t
        where t.booking_id=b.id) then 'duplicate-payment'
      when i.state<>'held' or i.expires_at<=clock_timestamp() then 'expired-hold'
      else 'confirmed' end;
    insert into studio.public_transactions(invoice,booking_id,amount_sen,channel,currency,outcome)
      values(tx.invoice,b.id,tx.amount,tx.channel,tx.currency,result) on conflict(invoice) do nothing;
    if found and result='confirmed' then
      update studio.inventory set state='confirmed' where id=i.id;
      insert into studio.public_confirmation_jobs(booking_id) values(b.id);
    end if;
  end loop;
end $$;

create function studio.public_confirmation_status(p_request uuid) returns jsonb
language sql stable security definer set search_path='' as $$
  select jsonb_build_object('state','queued')
  from studio.public_confirmation_jobs j join studio.bookings b on b.id=j.booking_id
  where b.request_id=p_request
$$;

revoke execute on function studio.public_payment_status(uuid),studio.public_claim_bill(uuid,boolean),
  studio.public_attach_bill(uuid,text),studio.public_payment_lookup(uuid,uuid,text),
  studio.public_record_payment(uuid,text,jsonb),studio.public_confirmation_status(uuid)
  from public,anon,authenticated,service_role;
grant execute on function studio.public_payment_status(uuid),studio.public_claim_bill(uuid,boolean),
  studio.public_attach_bill(uuid,text),studio.public_payment_lookup(uuid,uuid,text),
  studio.public_record_payment(uuid,text,jsonb),studio.public_confirmation_status(uuid) to service_role;
