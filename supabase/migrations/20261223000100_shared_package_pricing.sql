-- Browsing is independent of opening. The existing inventory trigger calls this
-- predicate on every new hold. Only synthetic fixtures override the opening date.
create or replace function studio.holds_open(p_day date, p_now timestamptz)
returns boolean language sql stable strict set search_path='' as $$
  select studio.calendar_day_allowed(p_day,p_now) and exists (
    select from studio.policy
    where p_now >= ((booking_opens + time '08:00') at time zone 'Asia/Kuala_Lumpur'))
$$;
revoke execute on function studio.holds_open(date,timestamptz) from public,anon,authenticated,service_role;

create table studio.package_types (
  code text primary key check (code in ('couple','family')),
  name text not null unique check (btrim(name) <> '')
);

insert into studio.package_types(code,name) values
  ('couple','Couple Package'),('family','Family Package');

create table studio.package_rate_versions (
  id uuid primary key default gen_random_uuid(),
  package_code text not null references studio.package_types(code),
  version_no integer not null check (version_no > 0),
  price_sen integer not null check (price_sen between 1 and 2147483647),
  created_by uuid references studio.dashboard_members,
  created_at timestamptz not null default clock_timestamp(),
  unique(package_code,id),
  unique(package_code,version_no)
);

create table studio.package_rule_versions (
  id uuid primary key default gen_random_uuid(),
  package_code text not null references studio.package_types(code),
  version_no integer not null check (version_no > 0),
  min_non_infants integer not null check (min_non_infants between 1 and 20),
  max_non_infants integer check (max_non_infants between min_non_infants and 20),
  included_non_infants integer not null check (included_non_infants between 0 and 20),
  extra_pax_sen integer not null check (extra_pax_sen between 0 and 2147483647),
  max_infants integer check (max_infants between 0 and 20),
  infant_age_months integer not null check (infant_age_months between 1 and 120),
  created_by uuid references studio.dashboard_members,
  created_at timestamptz not null default clock_timestamp(),
  unique(package_code,id),
  unique(package_code,version_no)
);

create table studio.package_current (
  package_code text primary key references studio.package_types(code),
  rate_version_id uuid not null,
  rule_version_id uuid not null,
  foreign key(package_code,rate_version_id)
    references studio.package_rate_versions(package_code,id),
  foreign key(package_code,rule_version_id)
    references studio.package_rule_versions(package_code,id)
);

insert into studio.package_rate_versions(package_code,version_no,price_sen)
values ('couple',1,9000),('family',1,15000);

insert into studio.package_rule_versions
  (package_code,version_no,min_non_infants,max_non_infants,included_non_infants,
   extra_pax_sen,max_infants,infant_age_months)
values
  ('couple',1,2,2,2,0,1,24),
  ('family',1,1,null,8,1000,null,24);

insert into studio.package_current(package_code,rate_version_id,rule_version_id)
select t.code,r.id,q.id
from studio.package_types t
join studio.package_rate_versions r on r.package_code=t.code and r.version_no=1
join studio.package_rule_versions q on q.package_code=t.code and q.version_no=1;

create function studio.package_terms_content(p_base text) returns text
language sql stable security definer set search_path='' as $$
  select rtrim(coalesce(p_base,''))||E'\n\nPackage pricing and participant terms:\n'
    ||'Use ages on the session date. Everyone, including babies under 2 years old, counts toward the room limit.'||E'\n'
    ||(select string_agg(t.name||' RM'||to_char(r.price_sen/100.0,'FM999999990.00')
      ||'. Age 2 and above: '||case when q.min_non_infants=q.max_non_infants then 'exactly '||q.min_non_infants
        when q.max_non_infants is null then 'at least '||q.min_non_infants
        else q.min_non_infants||' to '||q.max_non_infants end
      ||'. '||q.included_non_infants||' included. '
      ||case when q.max_non_infants<=q.included_non_infants then ''
        else 'Each extra person aged 2+ costs RM'||to_char(q.extra_pax_sen/100.0,'FM999999990.00')||'. ' end
      ||case when q.max_infants is null then 'Babies under 2 years old are free.'
        when q.max_infants=0 then 'Babies cannot join this package.'
        when q.max_infants=1 then '1 baby under 2 years old joins for free.'
        else 'Up to '||q.max_infants||' babies under 2 years old join for free.' end,
      E'\n' order by c.package_code)
      from studio.package_current c join studio.package_types t on t.code=c.package_code
      join studio.package_rate_versions r on r.id=c.rate_version_id
      join studio.package_rule_versions q on q.id=c.rule_version_id)
    ||E'\nPay a 30% deposit now and the balance at the studio. After confirmation you cannot reduce your group size. '
    ||'Ask staff on arrival about extra guests or an upgrade. We use the prices and rules from your booking and credit your deposit and any payments already made. No second deposit is due.'
$$;

create function studio.refresh_package_terms(p_expected_terms_id uuid) returns uuid
language plpgsql security definer set search_path='' as $$
declare
  current_id uuid;
  current_text text;
  new_id uuid;
  marker text:=E'\n\nPackage pricing and participant terms:\n';
begin
  select p.terms_id,t.content into current_id,current_text
    from studio.policy p join studio.terms_versions t on t.id=p.terms_id
    where p.singleton for update of p;
  if not found or current_id is distinct from p_expected_terms_id then
    raise exception 'Current terms changed' using errcode='P0410';
  end if;
  insert into studio.terms_versions(content)
    values(studio.package_terms_content(split_part(current_text,marker,1)))
    returning id into new_id;
  update studio.policy set terms_id=new_id where singleton;
  return new_id;
end $$;

do $$
declare
  current_terms text;
  next_terms uuid;
  marker text:=E'\n\nPackage pricing and participant terms:\n';
begin
  select t.content into current_terms
    from studio.policy p join studio.terms_versions t on t.id=p.terms_id for update of p;
  if found then
    insert into studio.terms_versions(content)
    values(studio.package_terms_content(split_part(current_terms,marker,1)))
    returning id into next_terms;
    update studio.policy set terms_id=next_terms;
  end if;
end $$;

create table studio.room_package_offers (
  room_id uuid not null references studio.rooms,
  package_code text not null references studio.package_types(code),
  created_at timestamptz not null default clock_timestamp(),
  primary key(room_id,package_code)
);

insert into studio.room_package_offers(room_id,package_code)
select r.id,t.code from studio.rooms r cross join studio.package_types t
on conflict(room_id,package_code) do nothing;

create table studio.package_rate_changes (
  request_id uuid primary key,
  package_code text not null references studio.package_types(code),
  changed_by uuid not null references studio.dashboard_members,
  expected_rate_version uuid not null,
  expected_terms_id uuid not null references studio.terms_versions,
  previous_rate_version uuid not null,
  new_rate_version uuid not null,
  previous_terms_id uuid not null references studio.terms_versions,
  new_terms_id uuid not null references studio.terms_versions,
  previous_price_sen integer not null,
  new_price_sen integer not null,
  changed_at timestamptz not null default clock_timestamp()
);

create table studio.package_rule_changes (
  request_id uuid primary key,
  package_code text not null references studio.package_types(code),
  changed_by uuid not null references studio.dashboard_members,
  expected_rule_version uuid not null,
  expected_terms_id uuid not null references studio.terms_versions,
  previous_rule_version uuid not null,
  new_rule_version uuid not null,
  previous_terms_id uuid not null references studio.terms_versions,
  new_terms_id uuid not null references studio.terms_versions,
  changed_at timestamptz not null default clock_timestamp()
);

create table studio.room_capacity_changes (
  room_id uuid not null references studio.rooms,
  request_id uuid not null,
  expected_capacity integer not null check (expected_capacity between 1 and 20),
  new_capacity integer not null check (new_capacity between 1 and 20),
  changed_by uuid not null references studio.dashboard_members,
  changed_at timestamptz not null default clock_timestamp(),
  primary key(room_id,request_id)
);

create table studio.booking_package_snapshots (
  booking_id uuid primary key references studio.bookings,
  room_id uuid not null,
  package_code text not null references studio.package_types(code),
  rate_version_id uuid not null,
  rule_version_id uuid not null,
  family_upgrade_package_code text,
  family_upgrade_rate_version_id uuid,
  family_upgrade_rule_version_id uuid,
  base_price_sen integer not null check (base_price_sen between 1 and 2147483647),
  non_infant_count integer not null check (non_infant_count between 1 and 20),
  infant_count integer not null check (infant_count between 0 and 20),
  additional_pax integer not null check (additional_pax between 0 and 20),
  pax_surcharge_sen bigint not null check (pax_surcharge_sen between 0 and 2147483647),
  created_at timestamptz not null default clock_timestamp(),
  foreign key(package_code,rate_version_id)
    references studio.package_rate_versions(package_code,id),
  foreign key(package_code,rule_version_id)
    references studio.package_rule_versions(package_code,id),
  foreign key(room_id,package_code)
    references studio.room_package_offers(room_id,package_code),
  foreign key(family_upgrade_package_code,family_upgrade_rate_version_id)
    references studio.package_rate_versions(package_code,id) match full,
  foreign key(family_upgrade_package_code,family_upgrade_rule_version_id)
    references studio.package_rule_versions(package_code,id) match full,
  check (non_infant_count+infant_count between 1 and 20),
  check ((package_code='couple' and family_upgrade_package_code is not distinct from 'family'
      and family_upgrade_rate_version_id is not null
      and family_upgrade_rule_version_id is not null)
    or (package_code='family' and family_upgrade_package_code is null
      and family_upgrade_rate_version_id is null
      and family_upgrade_rule_version_id is null))
);

alter table studio.bookings alter column package_id drop not null;
alter table studio.bookings add column pricing_model text not null default 'legacy_room_rate'
  check (pricing_model in ('legacy_room_rate','shared_package_v2'));
alter table studio.bookings add constraint booking_pricing_model_shape check (
  (pricing_model='legacy_room_rate' and package_id is not null)
  or (pricing_model='shared_package_v2' and package_id is null)
);
-- Preserve the historical RM10 check only for legacy quotes. V2 uses its immutable rule.
alter table studio.bookings drop constraint booking_pax_charge,
  add constraint booking_pax_charge check (
    pax_surcharge_sen >= 0 and pax_surcharge_sen < price_sen
    and (pricing_model='shared_package_v2' or pax_surcharge_sen=additional_pax::bigint*1000));
alter table studio.guest_details
  add column non_infant_count integer,
  add column infant_count integer,
  add constraint guest_category_pair check (
    num_nonnulls(non_infant_count,infant_count)=0
    or (num_nonnulls(non_infant_count,infant_count)=2
      and non_infant_count between 1 and 20 and infant_count between 0 and 20
      and non_infant_count+infant_count=pax)
  );
alter table studio.rooms add constraint room_capacity_max_20 check (capacity between 1 and 20) not valid;
alter table studio.rooms validate constraint room_capacity_max_20;

create table studio.package_adjustments (
  booking_id uuid not null references studio.bookings,
  adjustment_no integer not null check (adjustment_no > 0),
  request_id uuid not null,
  package_code text not null references studio.package_types(code),
  rate_version_id uuid not null,
  rule_version_id uuid not null,
  non_infant_count integer not null check (non_infant_count between 1 and 20),
  infant_count integer not null check (infant_count between 0 and 20),
  additional_pax integer not null check (additional_pax between 0 and 20),
  total_sen integer not null check (total_sen between 1 and 2147483647),
  booking_revision integer not null check (booking_revision>=0),
  changed_by uuid not null references studio.dashboard_members,
  reason text not null check (char_length(btrim(reason)) between 1 and 240),
  recorded_at timestamptz not null default clock_timestamp(),
  primary key(booking_id,adjustment_no),
  unique(booking_id,request_id),
  foreign key(package_code,rate_version_id)
    references studio.package_rate_versions(package_code,id),
  foreign key(package_code,rule_version_id)
    references studio.package_rule_versions(package_code,id),
  check (non_infant_count+infant_count between 1 and 20)
);

alter table studio.package_types enable row level security;
alter table studio.package_rate_versions enable row level security;
alter table studio.package_rule_versions enable row level security;
alter table studio.package_current enable row level security;
alter table studio.room_package_offers enable row level security;
alter table studio.package_rate_changes enable row level security;
alter table studio.package_rule_changes enable row level security;
alter table studio.room_capacity_changes enable row level security;
alter table studio.booking_package_snapshots enable row level security;
alter table studio.package_adjustments enable row level security;
revoke all on studio.package_types,studio.package_rate_versions,studio.package_rule_versions,
  studio.package_current,studio.room_package_offers,studio.package_rate_changes,
  studio.package_rule_changes,studio.room_capacity_changes,studio.booking_package_snapshots,
  studio.package_adjustments from public,anon,authenticated,service_role;

create function studio.reject_package_history_mutation() returns trigger
language plpgsql set search_path='' as $$
begin
  raise exception 'package history is immutable' using errcode='55000';
end $$;
revoke all on function studio.reject_package_history_mutation() from public,anon,authenticated,service_role;

create trigger package_rate_versions_immutable before update or delete
  on studio.package_rate_versions for each row execute function studio.reject_package_history_mutation();
create trigger package_rule_versions_immutable before update or delete
  on studio.package_rule_versions for each row execute function studio.reject_package_history_mutation();
create trigger booking_package_snapshots_immutable before update or delete
  on studio.booking_package_snapshots for each row execute function studio.reject_package_history_mutation();
create trigger package_adjustments_immutable before update or delete
  on studio.package_adjustments for each row execute function studio.reject_package_history_mutation();

-- Moves, payments and adjustments have separate ledgers. Never rewrite a v2 quote.
create trigger package_checkout_immutable before update on studio.bookings
  for each row when (old.pricing_model='shared_package_v2' or new.pricing_model='shared_package_v2')
  execute function studio.reject_package_history_mutation();
create trigger package_guest_identity before update of booking_id on studio.guest_details
  for each row when (old.booking_id is distinct from new.booking_id)
  execute function studio.reject_package_history_mutation();

create function studio.enforce_booking_package_integrity() returns trigger
language plpgsql security definer set search_path='' as $$
declare
  target uuid;
  booking studio.bookings%rowtype;
  snapshot studio.booking_package_snapshots%rowtype;
  guest studio.guest_details%rowtype;
  snapshot_count integer;
  parts record;
begin
  if tg_table_name='bookings' then
    target:=coalesce(new.id,old.id);
  else
    target:=coalesce(new.booking_id,old.booking_id);
  end if;
  select * into booking from studio.bookings where id=target;
  if not found then return null; end if;

  select count(*) into snapshot_count from studio.booking_package_snapshots
    where booking_id=target;
  if booking.pricing_model='legacy_room_rate' then
    if snapshot_count<>0 then
      raise exception 'legacy bookings cannot have a shared-package snapshot' using errcode='23514';
    end if;
    return null;
  end if;
  if snapshot_count<>1 then
    raise exception 'shared-package booking requires exactly one package snapshot' using errcode='23514';
  end if;
  select * into strict snapshot from studio.booking_package_snapshots where booking_id=target;
  select * into guest from studio.guest_details where booking_id=target;
  if not found or row(snapshot.room_id,guest.non_infant_count,guest.infant_count,guest.pax,
        booking.price_sen,booking.additional_pax,booking.pax_surcharge_sen)
      is distinct from row(booking.room_id,snapshot.non_infant_count,snapshot.infant_count,
        snapshot.non_infant_count+snapshot.infant_count,snapshot.base_price_sen::bigint+snapshot.pax_surcharge_sen,
        snapshot.additional_pax,snapshot.pax_surcharge_sen) then
    raise exception 'shared-package booking snapshot does not match its booking' using errcode='23514';
  end if;
  -- Recompute from the agreed versions, never today's catalog or room limit.
  select * into strict parts from studio.package_quote_parts(snapshot.package_code,
    snapshot.rate_version_id,snapshot.rule_version_id,snapshot.non_infant_count,
    snapshot.infant_count,guest.capacity_snapshot);
  if row(snapshot.base_price_sen,snapshot.additional_pax,snapshot.pax_surcharge_sen,booking.price_sen)
    is distinct from row(parts.base_sen,parts.additional_pax,parts.pax_surcharge_sen,parts.total_sen) then
    raise exception 'package amounts disagree with booked rate or rules' using errcode='23514';
  end if;
  return null;
end $$;
revoke all on function studio.enforce_booking_package_integrity() from public,anon,authenticated,service_role;

create constraint trigger booking_package_integrity
  after insert or update on studio.bookings
  deferrable initially deferred for each row
  execute function studio.enforce_booking_package_integrity();
create constraint trigger package_snapshot_integrity
  after insert or update or delete on studio.booking_package_snapshots
  deferrable initially deferred for each row
  execute function studio.enforce_booking_package_integrity();
create constraint trigger package_guest_integrity
  after insert or update or delete on studio.guest_details
  deferrable initially deferred for each row
  execute function studio.enforce_booking_package_integrity();

create function studio.package_quote_parts(
  p_package_code text,p_rate_version uuid,p_rule_version uuid,
  p_non_infants integer,p_infants integer,p_capacity integer
) returns table(base_sen integer,additional_pax integer,pax_surcharge_sen bigint,total_sen bigint)
language plpgsql stable security definer set search_path='' as $$
declare
  rate integer;
  rule studio.package_rule_versions%rowtype;
  physical integer;
begin
  if p_package_code is null or p_non_infants is null or p_infants is null
    or p_non_infants not between 1 and 20 or p_infants not between 0 and 20
    or p_capacity is null or p_capacity not between 1 and 20 then
    raise exception 'invalid participant counts' using errcode='22023';
  end if;
  select price_sen into rate from studio.package_rate_versions
    where package_code=p_package_code and id=p_rate_version;
  if not found then raise exception 'invalid package rate version' using errcode='22023'; end if;
  select * into rule from studio.package_rule_versions
    where package_code=p_package_code and id=p_rule_version;
  if not found then raise exception 'invalid package rule version' using errcode='22023'; end if;
  physical:=p_non_infants+p_infants;
  if physical>p_capacity or physical>20
    or p_non_infants<rule.min_non_infants
    or (rule.max_non_infants is not null and p_non_infants>rule.max_non_infants)
    or (rule.max_infants is not null and p_infants>rule.max_infants) then
    raise exception 'package eligibility or room capacity exceeded' using errcode='22023';
  end if;
  base_sen:=rate;
  additional_pax:=greatest(0,p_non_infants-rule.included_non_infants);
  pax_surcharge_sen:=additional_pax::bigint*rule.extra_pax_sen;
  total_sen:=rate::bigint+pax_surcharge_sen;
  if total_sen>2147483647 then
    raise exception 'package total out of range' using errcode='22003';
  end if;
  return next;
end $$;

create function studio.package_quote(
  p_room uuid,p_package_code text,p_rate_version uuid,p_rule_version uuid,
  p_non_infants integer,p_infants integer,p_method text
) returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare
  room_row studio.rooms%rowtype;
  cfg studio.policy%rowtype;
  current_row studio.package_current%rowtype;
  amounts record;
  parts record;
begin
  if p_method is null or p_method not in ('fpx','qr') then
    raise exception 'invalid payment method' using errcode='22023';
  end if;
  select * into cfg from studio.policy for share;
  if not found then raise exception 'Studio policy unavailable' using errcode='22023'; end if;
  select * into current_row from studio.package_current
    where package_code=p_package_code for share;
  if not found then raise exception 'package unavailable' using errcode='22023'; end if;
  select * into room_row from studio.rooms where id=p_room and active for share;
  if not found or not exists(select from studio.room_package_offers o
      where o.room_id=p_room and o.package_code=p_package_code) then
    raise exception 'package is not offered in this room' using errcode='22023';
  end if;
  if row(current_row.rate_version_id,current_row.rule_version_id)
    is distinct from row(p_rate_version,p_rule_version) then
    raise exception 'package price or rules changed' using errcode='P0410';
  end if;
  select * into parts from studio.package_quote_parts(
    p_package_code,p_rate_version,p_rule_version,p_non_infants,p_infants,room_row.capacity);
  select * into amounts from studio.quote(parts.total_sen::integer,p_method);
  if amounts.surcharge is null then raise exception 'payment method unavailable' using errcode='22023'; end if;
  return jsonb_build_object('packageCode',p_package_code,
    'rateVersion',p_rate_version,'ruleVersion',p_rule_version,
    'basePriceSen',parts.base_sen,'additionalPax',parts.additional_pax,
    'paxSurchargeSen',parts.pax_surcharge_sen,'totalSen',parts.total_sen,
    'depositSen',amounts.deposit,'feeSen',amounts.surcharge,
    'onlineSen',amounts.deposit+amounts.surcharge,
    'balanceSen',parts.total_sen-amounts.deposit,
    'physicalCount',p_non_infants+p_infants,'capacity',room_row.capacity,
    'terms',cfg.terms_id);
end $$;

-- Validate only at creation. Later edits must never reprice a historic snapshot.
create function studio.check_snapshot_versions() returns trigger
language plpgsql set search_path='' as $$
begin
  if not exists (
    select from studio.package_current c
    join studio.package_current f on f.package_code='family'
    join studio.bookings b on b.id=new.booking_id
    join studio.policy p on p.terms_id=b.terms_id
    cross join lateral studio.quote(b.price_sen,b.method) amount
    where c.package_code=new.package_code
      and c.rate_version_id=new.rate_version_id and c.rule_version_id=new.rule_version_id
      and b.surcharge_sen=amount.surcharge
      and (new.package_code='family' or (f.rate_version_id=new.family_upgrade_rate_version_id
        and f.rule_version_id=new.family_upgrade_rule_version_id))
  ) then
    raise exception 'booking versions or fee disagree with the active quote' using errcode='23514';
  end if;
  return new;
end $$;
revoke all on function studio.check_snapshot_versions() from public,anon,authenticated,service_role;
create trigger package_versions_at_insert after insert on studio.booking_package_snapshots
  for each row execute function studio.check_snapshot_versions();

create function studio.booking_effective_pax(p_booking uuid) returns integer
language sql stable security definer set search_path='' as $$
  select coalesce(
    (select a.non_infant_count+a.infant_count from studio.package_adjustments a
      where a.booking_id=p_booking order by a.adjustment_no desc limit 1),
    (select s.non_infant_count+s.infant_count from studio.booking_package_snapshots s
      where s.booking_id=p_booking),
    (select g.pax from studio.guest_details g where g.booking_id=p_booking))
$$;

create function studio.booking_effective_total(p_booking uuid) returns bigint
language sql stable security definer set search_path='' as $$
  select coalesce((select a.total_sen from studio.package_adjustments a
    where a.booking_id=p_booking order by a.adjustment_no desc limit 1),
    case when b.pricing_model='legacy_room_rate' then r.price_sen::bigint
      else b.price_sen::bigint end)
  from studio.bookings b
  join studio.current_reservations r on r.id=b.id
  where b.id=p_booking
$$;

revoke all on function studio.booking_effective_pax(uuid),studio.booking_effective_total(uuid)
  from public,anon,authenticated,service_role;

create function studio.package_booking_details(p_booking uuid) returns jsonb
language sql stable security definer set search_path='' as $$
  select jsonb_build_object(
    'packageCode',coalesce(a.package_code,s.package_code),
    'packageName',coalesce(t.name,b.package_name),
    'rateVersion',coalesce(a.rate_version_id,s.rate_version_id),
    'ruleVersion',coalesce(a.rule_version_id,s.rule_version_id),
    'familyUpgradeRateVersion',s.family_upgrade_rate_version_id,
    'familyUpgradeRuleVersion',s.family_upgrade_rule_version_id,
    'nonInfantCount',coalesce(a.non_infant_count,s.non_infant_count,g.non_infant_count),
    'infantCount',coalesce(a.infant_count,s.infant_count,g.infant_count),
    'basePriceSen',coalesce((select rv.price_sen from studio.package_rate_versions rv
      where rv.package_code=coalesce(a.package_code,s.package_code)
        and rv.id=coalesce(a.rate_version_id,s.rate_version_id)),s.base_price_sen),
    'additionalPax',coalesce(a.additional_pax,s.additional_pax,b.additional_pax),
    'paxSurchargeSen',coalesce(a.total_sen-
      (select rv.price_sen from studio.package_rate_versions rv
       where rv.package_code=a.package_code and rv.id=a.rate_version_id),
      s.pax_surcharge_sen,b.pax_surcharge_sen),
    'priceSen',b.price_sen,
    'physicalPax',studio.booking_effective_pax(b.id),
    'adjustedTotalSen',studio.booking_effective_total(b.id),
    'depositSen',b.deposit_sen,
    'surchargeSen',b.surcharge_sen,
    'onlineSen',b.online_sen,
    'balanceSen',greatest(0,studio.booking_effective_total(b.id)-
      b.deposit_sen-studio.studio_paid(b.id)),
    'adjustmentNo',coalesce(a.adjustment_no,0),
    'adjustments',(select coalesce(jsonb_agg(jsonb_build_object(
      'number',x.adjustment_no,'packageCode',x.package_code,
      'nonInfantCount',x.non_infant_count,'infantCount',x.infant_count,
      'additionalPax',x.additional_pax,'totalSen',x.total_sen,'reason',x.reason,
      'recordedAt',x.recorded_at) order by x.adjustment_no),'[]'::jsonb)
      from studio.package_adjustments x where x.booking_id=b.id),
    'legacy',s.booking_id is null)
  from studio.bookings b
  left join studio.booking_package_snapshots s on s.booking_id=b.id
  left join lateral (select * from studio.package_adjustments x where x.booking_id=b.id
    order by x.adjustment_no desc limit 1) a on true
  left join studio.guest_details g on g.booking_id=b.id
  left join studio.package_types t on t.code=coalesce(a.package_code,s.package_code)
  where b.id=p_booking
$$;

create function studio.current_package_counts(p_booking uuid)
returns table(package_code text,rate_version_id uuid,rule_version_id uuid,
  non_infant_count integer,infant_count integer)
language sql stable security definer set search_path='' as $$
  select coalesce(a.package_code,s.package_code),
    coalesce(a.rate_version_id,s.rate_version_id),
    coalesce(a.rule_version_id,s.rule_version_id),
    coalesce(a.non_infant_count,s.non_infant_count),
    coalesce(a.infant_count,s.infant_count)
  from studio.booking_package_snapshots s
  left join lateral (select * from studio.package_adjustments x where x.booking_id=s.booking_id
    order by x.adjustment_no desc limit 1) a on true
  where s.booking_id=p_booking
$$;

revoke all on function studio.package_quote_parts(text,uuid,uuid,integer,integer,integer),
  studio.package_booking_details(uuid),studio.booking_effective_pax(uuid),studio.booking_effective_total(uuid),
  studio.current_package_counts(uuid) from public,anon,authenticated,service_role;

create function public.studio_owner_update_package_rate(
  p_package_code text,p_expected_rate_version uuid,p_price_sen integer,
  p_expected_terms_id uuid,p_request uuid
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=studio.require_reschedule_owner();
  current_row studio.package_current%rowtype;
  previous studio.package_rate_versions%rowtype;
  new_version studio.package_rate_versions%rowtype;
  change studio.package_rate_changes%rowtype;
  next_version integer;
  current_terms_id uuid;
  next_terms_id uuid;
begin
  if p_package_code is null or p_package_code not in ('couple','family') or p_expected_rate_version is null
    or p_price_sen is null or p_price_sen not between 1 and 2147483647
    or p_expected_terms_id is null or p_request is null then
    raise exception 'invalid package price update' using errcode='22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_request::text,731));
  perform pg_advisory_xact_lock(184092,1);
  select * into change from studio.package_rate_changes where request_id=p_request;
  if found then
    if change.changed_by<>actor or change.package_code<>p_package_code
      or change.expected_rate_version<>p_expected_rate_version
      or change.expected_terms_id<>p_expected_terms_id or change.new_price_sen<>p_price_sen then
      raise exception 'request key already used' using errcode='22023';
    end if;
    return jsonb_build_object('updated',true,'packageCode',change.package_code,
      'rateVersion',change.new_rate_version,'priceSen',change.new_price_sen,'termsId',change.new_terms_id);
  end if;
  select terms_id into current_terms_id from studio.policy where singleton for update;
  if current_terms_id is distinct from p_expected_terms_id then
    raise exception 'Current terms changed' using errcode='P0410';
  end if;
  select * into current_row from studio.package_current where package_code=p_package_code for update;
  if not found or current_row.rate_version_id<>p_expected_rate_version then
    raise exception 'package price changed' using errcode='P0410';
  end if;
  select * into strict previous from studio.package_rate_versions
    where package_code=p_package_code and id=current_row.rate_version_id;
  if previous.price_sen=p_price_sen then
    new_version:=previous;
    next_terms_id:=current_terms_id;
  else
    select coalesce(max(version_no),0)+1 into next_version from studio.package_rate_versions
      where package_code=p_package_code;
    insert into studio.package_rate_versions(package_code,version_no,price_sen,created_by)
      values(p_package_code,next_version,p_price_sen,actor) returning * into new_version;
    update studio.package_current set rate_version_id=new_version.id where package_code=p_package_code;
    next_terms_id:=studio.refresh_package_terms(current_terms_id);
  end if;
  insert into studio.package_rate_changes(request_id,package_code,changed_by,expected_rate_version,
    expected_terms_id,previous_rate_version,new_rate_version,previous_terms_id,new_terms_id,
    previous_price_sen,new_price_sen)
  values(p_request,p_package_code,actor,p_expected_rate_version,p_expected_terms_id,previous.id,
    new_version.id,current_terms_id,next_terms_id,previous.price_sen,new_version.price_sen);
  return jsonb_build_object('updated',previous.price_sen<>new_version.price_sen,
    'packageCode',p_package_code,'rateVersion',new_version.id,
    'priceSen',new_version.price_sen,'termsId',next_terms_id);
end $$;

create function public.studio_owner_update_package_rules(
  p_package_code text,p_expected_rule_version uuid,p_min_non_infants integer,
  p_max_non_infants integer,p_included_non_infants integer,p_extra_pax_sen integer,
  p_max_infants integer,p_infant_age_months integer,p_expected_terms_id uuid,p_request uuid
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=studio.require_reschedule_owner();
  current_row studio.package_current%rowtype;
  previous studio.package_rule_versions%rowtype;
  new_version studio.package_rule_versions%rowtype;
  change studio.package_rule_changes%rowtype;
  next_version integer;
  current_terms_id uuid;
  next_terms_id uuid;
begin
  if p_package_code is null or p_package_code not in ('couple','family')
    or p_expected_rule_version is null or p_expected_terms_id is null or p_request is null
    or p_min_non_infants is null or p_min_non_infants not between 1 and 20
    or (p_max_non_infants is not null and (p_max_non_infants<p_min_non_infants or p_max_non_infants>20))
    or p_included_non_infants is null or p_included_non_infants not between 0 and 20
    or p_extra_pax_sen is null or p_extra_pax_sen not between 0 and 2147483647
    or (p_max_infants is not null and p_max_infants not between 0 and 20)
    or p_infant_age_months is distinct from 24 then
    raise exception 'invalid package rule update' using errcode='22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_request::text,732));
  perform pg_advisory_xact_lock(184092,1);
  select * into change from studio.package_rule_changes where request_id=p_request;
  if found then
    if change.changed_by<>actor or change.package_code<>p_package_code
      or change.expected_rule_version<>p_expected_rule_version
      or change.expected_terms_id<>p_expected_terms_id then
      raise exception 'request key already used' using errcode='22023';
    end if;
    select * into strict new_version from studio.package_rule_versions
      where package_code=change.package_code and id=change.new_rule_version;
    if row(new_version.min_non_infants,new_version.max_non_infants,new_version.included_non_infants,
        new_version.extra_pax_sen,new_version.max_infants,new_version.infant_age_months)
      is distinct from row(p_min_non_infants,p_max_non_infants,p_included_non_infants,
        p_extra_pax_sen,p_max_infants,p_infant_age_months) then
      raise exception 'request key already used' using errcode='22023';
    end if;
    return jsonb_build_object('updated',true,'packageCode',change.package_code,
      'ruleVersion',new_version.id,'termsId',change.new_terms_id);
  end if;
  select terms_id into current_terms_id from studio.policy where singleton for update;
  if current_terms_id is distinct from p_expected_terms_id then
    raise exception 'Current terms changed' using errcode='P0410';
  end if;
  select * into current_row from studio.package_current where package_code=p_package_code for update;
  if not found or current_row.rule_version_id<>p_expected_rule_version then
    raise exception 'package rules changed' using errcode='P0410';
  end if;
  select * into strict previous from studio.package_rule_versions
    where package_code=p_package_code and id=current_row.rule_version_id;
  if row(previous.min_non_infants,previous.max_non_infants,previous.included_non_infants,
      previous.extra_pax_sen,previous.max_infants,previous.infant_age_months)
    is not distinct from row(p_min_non_infants,p_max_non_infants,p_included_non_infants,
      p_extra_pax_sen,p_max_infants,p_infant_age_months) then
    new_version:=previous;
    next_terms_id:=current_terms_id;
  else
    select coalesce(max(version_no),0)+1 into next_version from studio.package_rule_versions
      where package_code=p_package_code;
    insert into studio.package_rule_versions(package_code,version_no,min_non_infants,max_non_infants,
      included_non_infants,extra_pax_sen,max_infants,infant_age_months,created_by)
    values(p_package_code,next_version,p_min_non_infants,p_max_non_infants,p_included_non_infants,
      p_extra_pax_sen,p_max_infants,p_infant_age_months,actor) returning * into new_version;
    update studio.package_current set rule_version_id=new_version.id where package_code=p_package_code;
    next_terms_id:=studio.refresh_package_terms(current_terms_id);
  end if;
  insert into studio.package_rule_changes(request_id,package_code,changed_by,expected_rule_version,
    expected_terms_id,previous_rule_version,new_rule_version,previous_terms_id,new_terms_id)
  values(p_request,p_package_code,actor,p_expected_rule_version,p_expected_terms_id,
    current_row.rule_version_id,new_version.id,current_terms_id,next_terms_id);
  return jsonb_build_object('updated',previous.id<>new_version.id,'packageCode',p_package_code,
    'ruleVersion',new_version.id,'termsId',next_terms_id);
end $$;

create function public.studio_owner_update_room_capacity(
  p_room uuid,p_expected_capacity integer,p_capacity integer,p_request uuid
) returns boolean language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=studio.require_reschedule_owner();
  current_capacity integer;
  prior studio.room_capacity_changes%rowtype;
begin
  if p_room is null or p_request is null or p_expected_capacity is null
    or p_capacity is null or p_expected_capacity not between 1 and 20 or p_capacity not between 1 and 20 then
    raise exception 'invalid room capacity' using errcode='22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_request::text,733));
  select capacity into current_capacity from studio.rooms where id=p_room and active for update;
  if not found then raise exception 'room unavailable' using errcode='22023'; end if;
  select * into prior from studio.room_capacity_changes where room_id=p_room and request_id=p_request;
  if found then
    if prior.changed_by<>actor or prior.expected_capacity<>p_expected_capacity or prior.new_capacity<>p_capacity then
      raise exception 'request key already used' using errcode='22023';
    end if;
    return true;
  end if;
  if current_capacity<>p_expected_capacity then raise exception 'room settings changed' using errcode='P0410'; end if;
  if exists(select from studio.current_reservations b
      where b.room_id=p_room and b.state in ('held','confirmed')
        and studio.booking_effective_pax(b.id)>p_capacity) then
    raise exception 'capacity is below an existing booking' using errcode='22023';
  end if;
  update studio.rooms set capacity=p_capacity where id=p_room;
  insert into studio.room_capacity_changes(room_id,request_id,expected_capacity,new_capacity,changed_by)
    values(p_room,p_request,p_expected_capacity,p_capacity,actor);
  return true;
end $$;

create or replace function public.studio_owner_rooms() returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  cfg studio.policy%rowtype;
  room_rows jsonb;
  package_rows jsonb;
  closure_rows jsonb;
begin
  perform studio.require_reschedule_owner();
  select * into strict cfg from studio.policy;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',r.id,'name',r.name,'capacity',r.capacity,
    'description',r.description,'images',studio.room_image_ids(r.id),
    'offers',(select coalesce(jsonb_agg(o.package_code order by o.package_code),'[]'::jsonb)
      from studio.room_package_offers o where o.room_id=r.id)
  ) order by r.name,r.id),'[]'::jsonb) into room_rows
  from studio.rooms r where r.active;
  select coalesce(jsonb_agg(jsonb_build_object(
    'code',t.code,'name',t.name,'priceSen',rv.price_sen,
    'rateVersion',rv.id,'ruleVersion',qv.id,
    'rules',jsonb_build_object('minNonInfants',qv.min_non_infants,
      'maxNonInfants',qv.max_non_infants,'includedNonInfants',qv.included_non_infants,
      'extraPaxSen',qv.extra_pax_sen,'maxInfants',qv.max_infants,
      'infantAgeMonths',qv.infant_age_months)
  ) order by case t.code when 'couple' then 1 else 2 end),'[]'::jsonb) into package_rows
  from studio.package_types t
  join studio.package_current c on c.package_code=t.code
  join studio.package_rate_versions rv on rv.package_code=t.code and rv.id=c.rate_version_id
  join studio.package_rule_versions qv on qv.package_code=t.code and qv.id=c.rule_version_id;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',c.id,'startsAt',c.starts_at,'endsAt',c.ends_at,'reason',c.reason,
    'fullDay',(c.starts_at at time zone 'Asia/Kuala_Lumpur')::time=time '00:00'
      and c.ends_at-c.starts_at=interval '1 day',
    'rooms',(select jsonb_agg(r.name order by r.name,r.id)
      from studio.inventory i join studio.rooms r on r.id=i.room_id where i.closure_id=c.id)
  ) order by c.starts_at,c.id),'[]'::jsonb) into closure_rows
  from studio.room_closures c where c.reopened_at is null and c.ends_at>statement_timestamp();
  return jsonb_build_object('rooms',room_rows,'packages',package_rows,'closures',closure_rows,
    'terms',cfg.terms_id,
    'firstDay',cfg.first_session,'lastDay',cfg.last_session,
    'today',(statement_timestamp() at time zone 'Asia/Kuala_Lumpur')::date);
end $$;

create or replace function studio.dashboard_day(p_actor uuid,p_day date)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  level_name text;
  sessions jsonb;
begin
  select access_level into level_name from studio.dashboard_members
    where user_id=p_actor and active for share;
  if not found then raise exception 'Access denied' using errcode='42501'; end if;
  if p_day is null or not isfinite(p_day) then raise exception 'Missing day' using errcode='22023'; end if;
  select coalesce(jsonb_agg(
    jsonb_build_object('reference',b.reference,'room',b.room_name,
      'start',to_char(b.starts_at at time zone 'Asia/Kuala_Lumpur','HH24:MI'),
      'name',g.full_name,'pax',studio.booking_effective_pax(b.id),
      'package',case when level_name='owner' then package.details
        else package.details - array['basePriceSen','paxSurchargeSen','priceSen','adjustedTotalSen',
          'depositSen','surchargeSen','onlineSen','balanceSen','adjustments']::text[] end)
    || case when level_name='owner' then jsonb_build_object(
      'additionalPax',(package.details->>'additionalPax')::integer,
      'paxSurchargeSen',(package.details->>'paxSurchargeSen')::integer,
      'priceSen',studio.booking_effective_total(b.id),'depositSen',b.deposit_sen,
      'quotedBalanceSen',greatest(0,studio.booking_effective_total(b.id)-b.deposit_sen),
      'studioPaidSen',paid.total,
      'balanceDueSen',greatest(0,studio.booking_effective_total(b.id)-b.deposit_sen-paid.total),
      'reviewSen',greatest(0,b.deposit_sen+paid.total-studio.booking_effective_total(b.id)),
      'paymentReview',coalesce(m.studio_paid_sen>0,false),
      'studioPayments',coalesce(paid.entries,'[]'::jsonb),
      'revision',b.revision)
      else jsonb_build_object(
        'arrivalBalanceSen',greatest(0,studio.booking_effective_total(b.id)-b.deposit_sen-
          studio.studio_paid(b.id)),
        'studioPaidSen',studio.studio_paid(b.id),'revision',b.revision)
      end order by b.starts_at,b.room_name),'[]'::jsonb)
  into sessions
  from studio.current_reservations b join studio.guest_details g on g.booking_id=b.id
  cross join lateral (select studio.package_booking_details(b.id) details) package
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

-- A stale cancellation allow-list entry must not preserve owner powers after demotion.
create or replace function public.studio_staff_day(p_day date)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid();
  schedule jsonb:=studio.dashboard_day(actor,p_day);
begin
  return schedule || jsonb_build_object('canCancel',schedule->>'role'='owner' and exists (
    select from studio.cancellation_staff where user_id=actor and active
  ));
end $$;

create or replace function public.studio_staff_cancel(p_reference uuid,p_channel text)
returns boolean language plpgsql security definer set search_path='' as $$
begin
  return studio.cancel_customer_booking(p_reference,studio.require_reschedule_owner(),p_channel);
end $$;

create or replace function studio.move_reservation(
  p_reference uuid,p_room uuid,p_start timestamptz,p_expected_price integer,
  p_expected_revision integer,p_request uuid,p_channel text,p_approved boolean
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=studio.require_reschedule_owner();
  booking studio.current_reservations%rowtype;
  destination studio.rooms%rowtype;
  move studio.booking_changes%rowtype;
  destination_slot uuid;
  slot_start timestamptz;
  price bigint;
  day date;
  checked_at timestamptz;
  legacy boolean;
  approval_required boolean;
begin
  if p_room is null or p_start is null or not isfinite(p_start) or p_request is null
    or p_expected_price is null or p_expected_revision is null
    or p_channel is null or p_channel not in ('email','phone','text') then
    raise exception 'Invalid move' using errcode='22023';
  end if;
  perform from studio.bookings where reference=p_reference for update;
  if not found then raise exception 'Booking not found' using errcode='22023'; end if;
  select * into strict booking from studio.current_reservations where reference=p_reference;
  legacy:=not exists(select from studio.booking_package_snapshots s where s.booking_id=booking.id);
  select * into move from studio.booking_changes
    where booking_id=booking.id and request_id=p_request;
  if found then
    if move.changed_by<>actor or move.change_no<>p_expected_revision+1
      or move.to_price_sen<>p_expected_price or move.channel<>p_channel
      or (move.management_exception and p_approved is not true)
      or not exists(select from studio.inventory where id=move.to_slot
        and room_id=p_room and starts_at=p_start) then
      raise exception 'Request key already used' using errcode='22023';
    end if;
  else
    if booking.state<>'confirmed' or booking.revision<>p_expected_revision
      or (booking.room_id=p_room and booking.starts_at=p_start) then
      raise exception 'Booking changed or move has no effect' using errcode='22023';
    end if;
    perform from studio.policy for share;
    perform from studio.rooms where id in (booking.room_id,p_room) order by id for update;
    select * into destination from studio.rooms where id=p_room and active;
    if not found or studio.booking_effective_pax(booking.id)>destination.capacity then
      raise exception 'Room unavailable or capacity exceeded' using errcode='22023';
    end if;
    price:=studio.booking_effective_total(booking.id);
    if price<>p_expected_price then raise exception 'Booking price changed' using errcode='22023'; end if;
    if booking.room_id=p_room then destination.name:=booking.room_name; end if;
    day:=(p_start at time zone 'Asia/Kuala_Lumpur')::date;
    perform from studio.operating_windows where room_id=p_room and local_day=day for share;
    perform studio.expire_holds(p_room);
    checked_at:=clock_timestamp();
    if not studio.before_cutoff(p_start,checked_at)
      or not exists(select from studio.candidates(p_room,day) where starts_at=p_start) then
      raise exception 'Session is outside available booking hours' using errcode='22023';
    end if;
    approval_required:=studio.move_needs_approval(booking.revision,booking.starts_at,checked_at)
      or (legacy and booking.room_id<>p_room);
    if approval_required and p_approved is not true then
      raise exception 'Owner review required before this move' using errcode='P0001';
    end if;
    update studio.inventory set state='released'
      where id=booking.slot_id and state='confirmed';
    if not found then raise exception 'Booking is no longer confirmed' using errcode='22023'; end if;
    insert into studio.inventory(room_id,state,starts_at,occupied_until,expires_at)
      values(p_room,'confirmed',p_start,p_start+interval '40 minutes',checked_at)
      returning id into destination_slot;
    insert into studio.booking_changes(booking_id,change_no,request_id,from_slot,to_slot,
      from_price_sen,to_price_sen,to_room_name,changed_by,channel,management_exception)
    values(booking.id,booking.revision+1,p_request,booking.slot_id,destination_slot,
      booking.price_sen,price,destination.name,actor,p_channel,approval_required)
    returning * into move;
  end if;
  select starts_at into strict slot_start from studio.inventory where id=move.to_slot;
  return jsonb_build_object('room',move.to_room_name,
    'date',(slot_start at time zone 'Asia/Kuala_Lumpur')::date,
    'time',to_char(slot_start at time zone 'Asia/Kuala_Lumpur','HH24:MI'),
    'priceSen',move.to_price_sen,'depositSen',booking.deposit_sen,
    'balanceSen',greatest(0,move.to_price_sen-booking.deposit_sen-studio.studio_paid(booking.id)),
    'reviewSen',greatest(0,booking.deposit_sen+studio.studio_paid(booking.id)-move.to_price_sen),
    'revision',move.change_no,'legacyReviewRequired',legacy and booking.room_id<>p_room);
end $$;

create or replace function public.studio_staff_move_options(p_reference uuid,p_day date)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  booking studio.current_reservations%rowtype;
  guest_count integer;
  legacy boolean;
  effective_total bigint;
  room_rows jsonb;
begin
  perform studio.require_reschedule_owner();
  select * into booking from studio.current_reservations
    where reference=p_reference and state='confirmed';
  if not found then raise exception 'Booking is no longer confirmed' using errcode='22023'; end if;
  if p_day is null or not isfinite(p_day) then raise exception 'Invalid date' using errcode='22023'; end if;
  guest_count:=studio.booking_effective_pax(booking.id);
  legacy:=not exists(select from studio.booking_package_snapshots s where s.booking_id=booking.id);
  effective_total:=studio.booking_effective_total(booking.id);
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',r.id,'name',case when r.id=booking.room_id then booking.room_name else r.name end,
    'priceSen',effective_total,
    'times',(select coalesce(jsonb_agg(to_char(s.starts_at at time zone 'Asia/Kuala_Lumpur','HH24:MI')
      order by s.starts_at),'[]'::jsonb) from studio.available_slots(r.id,p_day) s)
  ) order by r.name,r.id),'[]'::jsonb)
  into room_rows from studio.rooms r
  where r.active and r.capacity>=guest_count;
  return jsonb_build_object('rooms',room_rows,'depositSen',booking.deposit_sen,
    'revision',booking.revision,'currentRoom',booking.room_name,
    'currentStart',to_char(booking.starts_at at time zone 'Asia/Kuala_Lumpur','DD Mon YYYY HH24:MI'),
    'studioPaidSen',studio.studio_paid(booking.id),
    'approvalRequired',studio.move_needs_approval(booking.revision,booking.starts_at,clock_timestamp()),
    'legacyReviewRequired',legacy);
end $$;

create function studio.require_arrival_staff() returns uuid
language plpgsql set search_path='' as $$
declare
  actor uuid:=auth.uid();
  level_name text;
begin
  select access_level into level_name from studio.dashboard_members
    where user_id=actor and active for share;
  if not found or level_name not in ('owner','staff') then
    raise exception 'Authorized staff access required' using errcode='42501';
  end if;
  return actor;
end $$;
revoke all on function studio.require_arrival_staff() from public,anon,authenticated,service_role;

create function public.studio_staff_arrival_quote(
  p_reference uuid,p_package_code text,p_non_infants integer,p_infants integer
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  booking studio.current_reservations%rowtype;
  snapshot studio.booking_package_snapshots%rowtype;
  current_counts record;
  selected_rate uuid;
  selected_rule uuid;
  room_capacity integer;
  adjustment_no integer;
  parts record;
begin
  perform studio.require_arrival_staff();
  if p_reference is null or p_package_code is null or p_package_code not in ('couple','family')
    or p_non_infants is null or p_infants is null
    or p_non_infants not between 1 and 20 or p_infants not between 0 and 20 then
    raise exception 'Invalid arrival quote' using errcode='22023';
  end if;
  select * into booking from studio.current_reservations
    where reference=p_reference and state='confirmed';
  if not found then raise exception 'Booking is not confirmed' using errcode='22023'; end if;
  select * into snapshot from studio.booking_package_snapshots where booking_id=booking.id;
  if not found then raise exception 'Legacy booking requires owner review' using errcode='P0412'; end if;
  select * into current_counts from studio.current_package_counts(booking.id);
  if current_counts.package_code is null then
    raise exception 'Legacy booking requires owner review' using errcode='P0412';
  end if;
  if p_package_code='couple' and current_counts.package_code<>'couple' then
    raise exception 'Package cannot be reduced' using errcode='22023';
  end if;
  if p_package_code='couple' then
    selected_rate:=snapshot.rate_version_id;
    selected_rule:=snapshot.rule_version_id;
  elsif current_counts.package_code='couple' then
    selected_rate:=snapshot.family_upgrade_rate_version_id;
    selected_rule:=snapshot.family_upgrade_rule_version_id;
  else
    selected_rate:=current_counts.rate_version_id;
    selected_rule:=current_counts.rule_version_id;
  end if;
  if selected_rate is null or selected_rule is null then
    raise exception 'Booking-time upgrade terms are unavailable' using errcode='P0412';
  end if;
  if p_non_infants<current_counts.non_infant_count
    or p_non_infants+p_infants<current_counts.non_infant_count+current_counts.infant_count then
    raise exception 'Participant count cannot be reduced' using errcode='22023';
  end if;
  select capacity into strict room_capacity from studio.rooms where id=booking.room_id;
  select * into parts from studio.package_quote_parts(
    p_package_code,selected_rate,selected_rule,p_non_infants,p_infants,room_capacity);
  if parts.total_sen<studio.booking_effective_total(booking.id) then
    raise exception 'Arrival price reduction requires review' using errcode='P0412';
  end if;
  select coalesce(max(adj.adjustment_no),0) into adjustment_no
    from studio.package_adjustments adj where adj.booking_id=booking.id;
  return jsonb_build_object('packageCode',p_package_code,'rateVersion',selected_rate,
    'ruleVersion',selected_rule,'basePriceSen',parts.base_sen,
    'additionalPax',parts.additional_pax,'paxSurchargeSen',parts.pax_surcharge_sen,
    'totalSen',parts.total_sen,'depositSen',booking.deposit_sen,
    'studioPaidSen',studio.studio_paid(booking.id),
    'balanceSen',greatest(0,parts.total_sen-booking.deposit_sen-studio.studio_paid(booking.id)),
    'nonInfantCount',p_non_infants,'infantCount',p_infants,
    'adjustmentNo',adjustment_no,'revision',booking.revision);
end $$;

create or replace function public.studio_staff_record_payment(
  p_reference uuid,p_amount_sen integer,p_method text,p_expected_revision integer,
  p_expected_paid_sen bigint,p_request uuid
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=studio.require_arrival_staff();
  target uuid;
  b studio.current_reservations%rowtype;
  entry studio.studio_payments%rowtype;
  paid_before bigint;
  due bigint;
  method_label text:=btrim(p_method);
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
    paid_before:=studio.studio_paid(target);
    if b.state<>'confirmed' or b.revision<>p_expected_revision or paid_before<>p_expected_paid_sen then
      raise exception 'Booking or payments changed' using errcode='P0409';
    end if;
    due:=greatest(0,studio.booking_effective_total(target)-b.deposit_sen-paid_before);
    if p_amount_sen>due then
      raise exception 'Payment is more than the remaining balance' using errcode='22023';
    end if;
    insert into studio.studio_payments(booking_id,request_id,amount_sen,method,recorded_by,
      revision,paid_before_sen,balance_before_sen)
    values(target,p_request,p_amount_sen,method_label,actor,b.revision,paid_before,due)
    returning * into entry;
  end if;
  return jsonb_build_object('payment',studio.studio_payment_entry(entry),
    'studioPaidSen',entry.paid_before_sen+entry.amount_sen,
    'balanceDueSen',entry.balance_before_sen-entry.amount_sen);
end $$;

create function public.studio_staff_record_arrival_adjustment(
  p_reference uuid,p_package_code text,p_non_infants integer,p_infants integer,
  p_reason text,p_expected_revision integer,p_expected_adjustment_no integer,
  p_expected_total integer,p_request uuid
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=studio.require_arrival_staff();
  target uuid;
  booking studio.current_reservations%rowtype;
  snapshot studio.booking_package_snapshots%rowtype;
  previous studio.package_adjustments%rowtype;
  existing studio.package_adjustments%rowtype;
  current_counts record;
  room_capacity integer;
  selected_rate uuid;
  selected_rule uuid;
  quote_row record;
  current_no integer:=0;
  reason_text text:=btrim(p_reason);
begin
  if p_reference is null or p_package_code is null or p_package_code not in ('couple','family')
    or p_non_infants is null or p_infants is null
    or p_non_infants not between 1 and 20 or p_infants not between 0 and 20
    or p_expected_revision is null or p_expected_revision<0
    or p_expected_adjustment_no is null or p_expected_adjustment_no<0
    or p_expected_total is null or p_expected_total<1 or p_request is null
    or reason_text is null or char_length(reason_text) not between 1 and 240
    or reason_text ~ '[[:cntrl:]]' then
    raise exception 'Invalid arrival adjustment' using errcode='22023';
  end if;
  select id into target from studio.bookings where reference=p_reference for update;
  if not found then raise exception 'Booking not found' using errcode='22023'; end if;
  select * into strict booking from studio.current_reservations where id=target;
  select * into existing from studio.package_adjustments
    where booking_id=target and request_id=p_request;
  if found then
    if existing.changed_by<>actor or existing.package_code<>p_package_code
      or existing.non_infant_count<>p_non_infants or existing.infant_count<>p_infants
      or existing.reason<>reason_text or existing.booking_revision<>p_expected_revision
      or existing.adjustment_no<>p_expected_adjustment_no+1
      or existing.total_sen<>p_expected_total then
      raise exception 'Request key already used' using errcode='22023';
    end if;
    return jsonb_build_object('adjustmentNo',existing.adjustment_no,
      'packageCode',existing.package_code,'nonInfantCount',existing.non_infant_count,
      'infantCount',existing.infant_count,'totalSen',existing.total_sen,
      'depositSen',booking.deposit_sen,'studioPaidSen',studio.studio_paid(target),
      'balanceSen',greatest(0,existing.total_sen-booking.deposit_sen-studio.studio_paid(target)),
      'rateVersion',existing.rate_version_id,'ruleVersion',existing.rule_version_id);
  end if;
  if booking.state<>'confirmed' then raise exception 'Booking is not confirmed' using errcode='22023'; end if;
  if booking.revision<>p_expected_revision then
    raise exception 'Booking changed' using errcode='P0409';
  end if;
  select * into snapshot from studio.booking_package_snapshots s where s.booking_id=target;
  if not found then raise exception 'Legacy booking requires owner review' using errcode='P0412'; end if;
  select * into current_counts from studio.current_package_counts(target);
  if current_counts.package_code is null then
    raise exception 'Legacy booking requires owner review before adjustment' using errcode='P0412';
  end if;
  if p_package_code='couple' and current_counts.package_code<>'couple' then
    raise exception 'Package cannot be reduced' using errcode='22023';
  end if;
  if p_package_code='couple' then
    selected_rate:=snapshot.rate_version_id;
    selected_rule:=snapshot.rule_version_id;
  elsif current_counts.package_code='couple' then
    selected_rate:=snapshot.family_upgrade_rate_version_id;
    selected_rule:=snapshot.family_upgrade_rule_version_id;
  else
    selected_rate:=current_counts.rate_version_id;
    selected_rule:=current_counts.rule_version_id;
  end if;
  if selected_rate is null or selected_rule is null then
    raise exception 'Booking-time upgrade terms are unavailable' using errcode='P0412';
  end if;
  select * into previous from studio.package_adjustments
    where booking_id=target order by adjustment_no desc limit 1 for update;
  if found then current_no:=previous.adjustment_no; end if;
  if current_no<>p_expected_adjustment_no then
    raise exception 'Arrival details changed' using errcode='P0409';
  end if;
  if p_non_infants<current_counts.non_infant_count
    or p_non_infants+p_infants<current_counts.non_infant_count+current_counts.infant_count then
    raise exception 'Participant count cannot be reduced' using errcode='22023';
  end if;
  select capacity into strict room_capacity from studio.rooms where id=booking.room_id for share;
  select * into quote_row from studio.package_quote_parts(
    p_package_code,selected_rate,selected_rule,p_non_infants,p_infants,room_capacity);
  if quote_row.total_sen<studio.booking_effective_total(target) then
    raise exception 'Arrival price reduction requires review' using errcode='P0412';
  end if;
  if quote_row.total_sen<>p_expected_total then
    raise exception 'Arrival quote changed' using errcode='P0410';
  end if;
  if p_package_code=current_counts.package_code
    and p_non_infants=current_counts.non_infant_count and p_infants=current_counts.infant_count then
    raise exception 'No participant changes to record' using errcode='22023';
  end if;
  insert into studio.package_adjustments(booking_id,adjustment_no,request_id,package_code,
    rate_version_id,rule_version_id,non_infant_count,infant_count,additional_pax,total_sen,
    booking_revision,changed_by,reason)
  values(target,current_no+1,p_request,p_package_code,selected_rate,selected_rule,p_non_infants,
    p_infants,quote_row.additional_pax,quote_row.total_sen::integer,booking.revision,actor,reason_text)
  returning * into existing;
  return jsonb_build_object('adjustmentNo',existing.adjustment_no,
    'packageCode',existing.package_code,'nonInfantCount',existing.non_infant_count,
    'infantCount',existing.infant_count,'totalSen',existing.total_sen,
    'depositSen',booking.deposit_sen,'studioPaidSen',studio.studio_paid(target),
    'balanceSen',greatest(0,existing.total_sen-booking.deposit_sen-studio.studio_paid(target)),
    'rateVersion',existing.rate_version_id,'ruleVersion',existing.rule_version_id);
end $$;

-- Guard the append-only ledger even if a future writer bypasses the staff RPC.
create function studio.check_adjustment_quote() returns trigger
language plpgsql set search_path='' as $$
declare
  booked studio.booking_package_snapshots%rowtype;
  counts record;
  parts record;
  next_no integer;
  capacity_limit integer;
begin
  perform 1 from studio.bookings where id=new.booking_id for update;
  select r.capacity into capacity_limit from studio.current_reservations b
    join studio.rooms r on r.id=b.room_id
    where b.id=new.booking_id and b.state='confirmed' and b.revision=new.booking_revision
    for share of r;
  select * into booked from studio.booking_package_snapshots where booking_id=new.booking_id;
  if not found or capacity_limit is null then
    raise exception 'adjustment requires current confirmed package booking' using errcode='23514';
  end if;
  select * into counts from studio.current_package_counts(new.booking_id);
  select coalesce(max(a.adjustment_no),0)+1 into next_no
    from studio.package_adjustments a where a.booking_id=new.booking_id;
  if new.adjustment_no is distinct from next_no
    or (counts.package_code='family' and new.package_code<>'family')
    or new.non_infant_count<counts.non_infant_count
    or new.non_infant_count+new.infant_count<counts.non_infant_count+counts.infant_count
    or row(new.package_code,new.non_infant_count,new.infant_count)
      is not distinct from row(counts.package_code,counts.non_infant_count,counts.infant_count)
    or new.total_sen<studio.booking_effective_total(new.booking_id) then
    raise exception 'invalid arrival adjustment sequence' using errcode='23514';
  end if;
  if new.package_code=booked.package_code then
    if row(new.rate_version_id,new.rule_version_id)
        is distinct from row(booked.rate_version_id,booked.rule_version_id) then
      raise exception 'adjustment differs from booked versions' using errcode='23514';
    end if;
  elsif row(new.package_code,new.rate_version_id,new.rule_version_id)
      is distinct from row(booked.family_upgrade_package_code,booked.family_upgrade_rate_version_id,
        booked.family_upgrade_rule_version_id) then
    raise exception 'adjustment differs from upgrade versions' using errcode='23514';
  end if;
  select * into parts from studio.package_quote_parts(new.package_code,new.rate_version_id,
    new.rule_version_id,new.non_infant_count,new.infant_count,capacity_limit);
  if row(new.additional_pax,new.total_sen) is distinct from row(parts.additional_pax,parts.total_sen) then
    raise exception 'adjustment differs from booked quote' using errcode='23514';
  end if;
  return new;
end $$;
revoke all on function studio.check_adjustment_quote() from public,anon,authenticated,service_role;
create trigger package_adjustment_quote before insert on studio.package_adjustments
  for each row execute function studio.check_adjustment_quote();

create function studio.create_package_hold(
  p_request uuid,p_room uuid,p_package_code text,p_rate_version uuid,p_rule_version uuid,
  p_start timestamptz,p_terms uuid,p_accepted boolean,p_method text,p_expected_total integer,
  p_expected_fee integer,p_non_infants integer,p_infants integer,
  p_name text,p_phone text,p_email text,p_notes text
) returns uuid language plpgsql security definer set search_path='' as $$
declare
  room_row studio.rooms%rowtype;
  cfg studio.policy%rowtype;
  prior studio.bookings%rowtype;
  snapshot studio.booking_package_snapshots%rowtype;
  guest studio.guest_details%rowtype;
  current_row studio.package_current%rowtype;
  family_current studio.package_current%rowtype;
  booking_id uuid;
  day date;
  now_at timestamptz;
  quote_row record;
  amounts record;
  package_name text;
  request_total bigint;
begin
  p_name:=btrim(p_name);
  p_phone:=btrim(p_phone);
  p_email:=btrim(p_email);
  p_notes:=nullif(btrim(p_notes),'');
  if p_request is null or p_room is null or p_package_code is null
    or p_package_code not in ('couple','family')
    or p_rate_version is null or p_rule_version is null or p_start is null or not isfinite(p_start)
    or p_terms is null or p_accepted is not true or p_method is null or p_method not in ('fpx','qr')
    or p_expected_total is null or p_expected_total<1 or p_expected_fee is null or p_expected_fee<0
    or p_non_infants is null or p_infants is null
    or p_non_infants not between 1 and 20 or p_infants not between 0 and 20
    or p_name is null or p_name !~ '[^[:space:]]' or p_name ~ '[[:cntrl:]]'
    or p_phone is null or p_phone !~ '[0-9]' or p_phone !~ '^[+0-9 ().-]+$'
    or p_email is null or p_email !~ '^[^@[:space:]]+@[^@[:space:]]+[.][^@[:space:]]+$'
    or coalesce(p_notes,'') ~ '[[:cntrl:]]' then
    raise exception 'invalid package hold' using errcode='22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_request::text,0));
  select * into prior from studio.bookings where request_id=p_request;
  if found then
    if prior.pricing_model<>'shared_package_v2' then
      raise exception 'request key already used' using errcode='22023';
    end if;
    select * into strict snapshot from studio.booking_package_snapshots s where s.booking_id=prior.id;
    select * into strict guest from studio.guest_details g where g.booking_id=prior.id;
    if row(prior.room_id,snapshot.package_code,snapshot.rate_version_id,snapshot.rule_version_id,
          prior.terms_id,prior.method,prior.price_sen,prior.surcharge_sen,guest.non_infant_count,
          guest.infant_count,guest.full_name,guest.phone,guest.email,guest.notes)
        is distinct from row(p_room,p_package_code,p_rate_version,p_rule_version,p_terms,p_method,
          p_expected_total,p_expected_fee,p_non_infants,p_infants,p_name,p_phone,p_email,p_notes)
      or not exists(select from studio.inventory where id=prior.id and starts_at=p_start) then
      raise exception 'request key already used' using errcode='22023';
    end if;
    perform studio.expire_holds(p_room);
    return prior.id;
  end if;

  select * into cfg from studio.policy for share;
  if not found or cfg.terms_id is distinct from p_terms then
    raise exception 'terms or quote changed' using errcode='P0410';
  end if;
  perform 1 from studio.package_current
    where package_code=any(case when p_package_code='couple'
      then array['couple','family'] else array[p_package_code] end)
    order by package_code for share;
  select * into current_row from studio.package_current
    where package_code=p_package_code for share;
  if not found then raise exception 'package unavailable' using errcode='22023'; end if;
  if row(current_row.rate_version_id,current_row.rule_version_id)
    is distinct from row(p_rate_version,p_rule_version) then
    raise exception 'package price or rules changed' using errcode='P0410';
  end if;
  select p.name into strict package_name from studio.package_types p where p.code=p_package_code;

  if p_package_code='couple' then
    select * into family_current from studio.package_current where package_code='family' for share;
    if not found then raise exception 'family upgrade rate unavailable' using errcode='22023'; end if;
  end if;
  select * into room_row from studio.rooms where id=p_room and active for update;
  if not found then raise exception 'room unavailable' using errcode='22023'; end if;
  if not exists(select from studio.room_package_offers
      where room_id=p_room and package_code=p_package_code) then
    raise exception 'package is not offered in this room' using errcode='22023';
  end if;
  select * into quote_row from studio.package_quote_parts(
    p_package_code,p_rate_version,p_rule_version,p_non_infants,p_infants,room_row.capacity);
  if quote_row.total_sen<>p_expected_total then
    raise exception 'package total changed' using errcode='P0410';
  end if;
  select * into amounts from studio.quote(quote_row.total_sen::integer,p_method);
  if amounts.surcharge is null or amounts.surcharge<>p_expected_fee then
    raise exception 'payment fee or channel changed' using errcode='P0410';
  end if;
  request_total:=quote_row.total_sen;
  if request_total>2147483647 then raise exception 'package total out of range' using errcode='22003'; end if;
  day:=(p_start at time zone 'Asia/Kuala_Lumpur')::date;
  perform from studio.operating_windows where room_id=p_room and local_day=day for share;
  if not exists(select from studio.candidates(p_room,day) where starts_at=p_start) then
    raise exception 'outside schedule' using errcode='22023';
  end if;
  perform studio.expire_holds(p_room);
  now_at:=clock_timestamp();
  if p_start<=now_at then raise exception 'session already started' using errcode='22023'; end if;
  insert into studio.inventory(room_id,state,starts_at,occupied_until,expires_at)
    values(p_room,'held',p_start,p_start+interval '40 minutes',
      least(p_start,now_at+make_interval(secs=>cfg.hold_seconds)))
    returning id into booking_id;
  insert into studio.bookings(id,request_id,room_id,package_id,room_name,package_name,
    terms_id,accepted_at,method,price_sen,deposit_sen,surcharge_sen,additional_pax,
    pax_surcharge_sen,pricing_model)
  values(booking_id,p_request,p_room,null,room_row.name,package_name,p_terms,now_at,p_method,
    request_total::integer,amounts.deposit,amounts.surcharge,quote_row.additional_pax,
    quote_row.pax_surcharge_sen,'shared_package_v2');
  insert into studio.guest_details(booking_id,full_name,pax,capacity_snapshot,phone,email,notes,
    non_infant_count,infant_count)
  values(booking_id,p_name,p_non_infants+p_infants,room_row.capacity,p_phone,p_email,p_notes,
    p_non_infants,p_infants);
  insert into studio.booking_package_snapshots(booking_id,room_id,package_code,rate_version_id,rule_version_id,
    family_upgrade_package_code,
    family_upgrade_rate_version_id,family_upgrade_rule_version_id,base_price_sen,
    non_infant_count,infant_count,additional_pax,pax_surcharge_sen)
  values(booking_id,p_room,p_package_code,p_rate_version,p_rule_version,
    case when p_package_code='couple' then 'family' end,
    case when p_package_code='couple' then family_current.rate_version_id end,
    case when p_package_code='couple' then family_current.rule_version_id end,
    quote_row.base_sen,p_non_infants,p_infants,quote_row.additional_pax,quote_row.pax_surcharge_sen);
  return booking_id;
end $$;

create or replace function studio.hold_status(p_request uuid) returns jsonb
language sql stable security definer set search_path='' as $$
  -- The receipt key is held by the customer. Internal notes belong to the owner view.
  select (studio.package_booking_details(b.id) - 'adjustments') || jsonb_build_object(
    'reference',b.reference,'room',r.room_name,
    'start',to_char(r.starts_at at time zone 'Asia/Kuala_Lumpur','DD Mon YYYY HH24:MI'),
    'online',b.online_sen,'balance',greatest(0,studio.booking_effective_total(b.id)-b.deposit_sen-
      studio.studio_paid(b.id)),'fee',b.surcharge_sen,
    'pax',studio.booking_effective_pax(b.id),
    'nonInfantCount',coalesce((studio.package_booking_details(b.id)->>'nonInfantCount')::integer,g.non_infant_count),
    'infantCount',coalesce((studio.package_booking_details(b.id)->>'infantCount')::integer,g.infant_count),
    'seconds',case when r.state='held' then
      greatest(0,ceil(extract(epoch from r.expires_at-statement_timestamp()))) else 0 end)
  from studio.bookings b join studio.current_reservations r on r.id=b.id
  left join studio.guest_details g on g.booking_id=b.id where b.request_id=p_request
$$;

create or replace function studio.available_slots(p_room uuid,p_day date)
returns table(starts_at timestamptz,ends_at timestamptz)
language sql stable security definer set search_path='' as $$
  select c.starts_at,c.starts_at+interval '30 minutes'
  from studio.candidates(p_room,p_day) c
  where c.starts_at>statement_timestamp()
    and exists(select from studio.rooms where id=p_room and active)
    and exists(select from studio.room_package_offers o join studio.package_current pc using(package_code)
      where o.room_id=p_room)
    and exists(select from studio.policy)
    and not exists(select from studio.inventory i where i.room_id=p_room
      and i.state in ('held','confirmed','blocked')
      and (i.state<>'held' or i.expires_at>statement_timestamp())
      and tstzrange(i.starts_at,i.occupied_until,'[)') &&
        tstzrange(c.starts_at,c.starts_at+interval '40 minutes','[)'))
  order by c.starts_at
$$;

create or replace function studio.catalog() returns setof jsonb
language sql stable security definer set search_path='' as $$
  select jsonb_build_object(
    'id',r.id,'name',r.name,'capacity',r.capacity,'theme',r.theme,
    'description',r.description,'images',studio.room_image_ids(r.id),
    'fees',jsonb_build_object('fpxSen',cfg.fpx_sen,'qrBasisPoints',cfg.qr_basis_points),
    'blockedDates',(select coalesce(jsonb_agg((c.starts_at at time zone 'Asia/Kuala_Lumpur')::date
      order by c.starts_at),'[]'::jsonb)
      from studio.room_closures c join studio.inventory i on i.closure_id=c.id
      where i.room_id=r.id and i.state='blocked'
        and (c.starts_at at time zone 'Asia/Kuala_Lumpur')::time=time '00:00'
        and c.ends_at-c.starts_at=interval '1 day'),
    'terms',t.id,'content',t.content,
    'offers',(select coalesce(jsonb_agg(jsonb_build_object(
      'code',pt.code,'name',pt.name,'rateVersion',rv.id,'ruleVersion',qv.id,
      'price',rv.price_sen,
      'rules',jsonb_build_object('minNonInfants',qv.min_non_infants,
        'maxNonInfants',qv.max_non_infants,'includedNonInfants',qv.included_non_infants,
        'extraPaxSen',qv.extra_pax_sen,'maxInfants',qv.max_infants,
        'infantAgeMonths',qv.infant_age_months),
      'quotes',(select jsonb_object_agg(m,jsonb_build_object('deposit',x.deposit,
        'fee',x.surcharge,'online',x.deposit+x.surcharge,'balance',rv.price_sen-x.deposit))
        from unnest(array['fpx','qr']) m cross join lateral studio.quote(rv.price_sen,m) x
        where x.surcharge is not null)
    ) order by case pt.code when 'couple' then 1 else 2 end),'[]'::jsonb)
    from studio.room_package_offers o
    join studio.package_types pt on pt.code=o.package_code
    join studio.package_current pc on pc.package_code=pt.code
    join studio.package_rate_versions rv on rv.package_code=pt.code and rv.id=pc.rate_version_id
    join studio.package_rule_versions qv on qv.package_code=pt.code and qv.id=pc.rule_version_id
    where o.room_id=r.id),
    'slots',(select coalesce(jsonb_object_agg(local_day::text,times),'{}'::jsonb)
      from (select cfg.first_session+n as local_day,
        jsonb_agg(to_char(s.starts_at at time zone 'Asia/Kuala_Lumpur','HH24:MI')
          order by s.starts_at) times
        from generate_series(0,cfg.last_session-cfg.first_session) n
        cross join lateral studio.available_slots(r.id,cfg.first_session+n) s group by n) days)
  )
  from studio.rooms r cross join studio.policy cfg
  join studio.terms_versions t on t.id=cfg.terms_id
  where r.active and exists(select from studio.room_package_offers o
    where o.room_id=r.id) order by r.name,r.id
$$;

create or replace function studio.sandbox_claim_email(p_daily integer) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  now_at timestamptz:=clock_timestamp();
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

  update studio.sandbox_email_jobs j set
    state=case when r.state='released' and j.attempts=0 then 'skipped' else 'review' end,
    reason=case when r.state='released' then 'booking-cancelled'
      when r.starts_at<=now_at then 'session-started' else 'booking-changed' end,
    claim=null,lease_until=null
  from studio.current_reservations r where j.booking_id=r.id and j.state='queued'
    and (r.state<>'confirmed' or r.starts_at<=now_at or (j.revision is not null and r.revision<>j.revision));

  update studio.sandbox_email_jobs set state='review',reason='delivery-unverified',claim=null,lease_until=null
  where state='queued' and (attempts>=4 or first_attempt_at<=now_at-interval '23 hours');

  select count(*) into daily_used from studio.sandbox_email_attempts where started_at>now_at-interval '24 hours';
  if daily_used>=p_daily or (select count(*) from studio.sandbox_email_attempts
      where started_at>now_at-interval '31 days')>=3000 then return null; end if;
  select j.id into summary_today from studio.sandbox_email_jobs j
    join studio.sandbox_email_attempts a on a.job_id=j.id
  where j.summary_day is not null and a.started_at>=date_trunc('day',now_at,'Asia/Kuala_Lumpur')
  order by a.started_at desc,a.id desc limit 1;
  customer_limit:=case when summary_today is null then p_daily-1 else p_daily end;

  select j.* into chosen from studio.sandbox_email_jobs j
    left join studio.current_reservations r on r.id=j.booking_id
  where j.state='queued' and j.next_attempt_at<=now_at and (
    (j.summary_day is not null and (summary_today is null or j.id=summary_today))
    or (j.booking_id is not null and daily_used<customer_limit))
  order by (j.summary_day is null),j.summary_day,r.starts_at,j.queued_at,j.id
  limit 1 for update of j;
  if not found then return null; end if;
  update studio.sandbox_email_jobs set claim=gen_random_uuid(),lease_until=now_at+interval '2 minutes'
    where id=chosen.id returning * into chosen;

  if chosen.booking_id is not null then
    select jsonb_build_object('reference',r.reference,'room',r.room_name,'start',r.starts_at,
      'revision',r.revision,'priceSen',studio.booking_effective_total(r.id),'depositSen',r.deposit_sen,
      'surchargeSen',r.surcharge_sen,
      'balanceSen',greatest(0,studio.booking_effective_total(r.id)-r.deposit_sen-studio.studio_paid(r.id)),
      'additionalPax',coalesce((package.details->>'additionalPax')::integer,b.additional_pax),
      'paxSurchargeSen',coalesce((package.details->>'paxSurchargeSen')::bigint,b.pax_surcharge_sen),
      'method',b.method,'fullName',g.full_name,'pax',studio.booking_effective_pax(r.id),'email',g.email,
      'acceptedPolicy',terms.content,'package',package.details)
    into snapshot from studio.current_reservations r
    join studio.guest_details g on g.booking_id=r.id
    join studio.bookings b on b.id=r.id
    join studio.terms_versions terms on terms.id=b.terms_id
    cross join lateral (select studio.package_booking_details(r.id) details) package
    where r.id=chosen.booking_id;
  elsif chosen.payload is null then
    select coalesce(jsonb_agg(jsonb_build_object('reference',r.reference,'guest',g.full_name,
      'room',r.room_name,'start',r.starts_at,'pax',studio.booking_effective_pax(r.id),
      'priceSen',studio.booking_effective_total(r.id),
      'additionalPax',coalesce((package.details->>'additionalPax')::integer,b.additional_pax),
      'paxSurchargeSen',coalesce((package.details->>'paxSurchargeSen')::bigint,b.pax_surcharge_sen),
      'state',r.state,'onlineSen',r.online_sen,'method',b.method,
      'depositSen',r.deposit_sen,'surchargeSen',r.surcharge_sen,
      'email',g.email,'phone',g.phone,
      'balanceSen',greatest(0,studio.booking_effective_total(r.id)-r.deposit_sen-studio.studio_paid(r.id)),
      'package',package.details)
      order by r.starts_at,r.reference),'[]'::jsonb)
    into snapshot from studio.sandbox_transactions t
    join studio.current_reservations r on r.id=t.booking_id
    join studio.guest_details g on g.booking_id=r.id
    join studio.bookings b on b.id=r.id
    cross join lateral (select studio.package_booking_details(r.id) details) package
    where t.outcome='confirmed'
      and t.verified_at>=chosen.summary_day::timestamp at time zone 'Asia/Kuala_Lumpur'
      and t.verified_at<(chosen.summary_day+1)::timestamp at time zone 'Asia/Kuala_Lumpur';
  end if;
  return jsonb_build_object('id',chosen.id,'token',chosen.claim,'summaryDay',chosen.summary_day,
    'snapshot',snapshot,'payload',chosen.payload);
end $$;

revoke all on function studio.create_package_hold(uuid,uuid,text,uuid,uuid,timestamptz,uuid,boolean,
  text,integer,integer,integer,integer,text,text,text,text),
  studio.package_quote(uuid,text,uuid,uuid,integer,integer,text),
  studio.package_quote_parts(text,uuid,uuid,integer,integer,integer),
  studio.package_booking_details(uuid),studio.booking_effective_pax(uuid),
  studio.booking_effective_total(uuid),
  studio.current_package_counts(uuid),studio.reject_package_history_mutation(),
  studio.package_terms_content(text),studio.refresh_package_terms(uuid),
  studio.create_hold(uuid,uuid,uuid,timestamptz,uuid,boolean,text,integer,text,integer,text,text,text),
  studio.reserve_internal(uuid,uuid,uuid,timestamptz,uuid,boolean,text,integer),
  studio.reserve_internal(uuid,uuid,uuid,timestamptz,uuid,boolean,text,integer,integer),
  public.studio_owner_update_room(uuid,uuid,integer,integer,integer,uuid)
  from public,anon,authenticated,service_role;
revoke all on function public.studio_owner_update_package_rate(text,uuid,integer,uuid,uuid),
  public.studio_owner_update_package_rules(text,uuid,integer,integer,integer,integer,integer,integer,uuid,uuid),
  public.studio_owner_update_room_capacity(uuid,integer,integer,uuid),
  public.studio_staff_arrival_quote(uuid,text,integer,integer),
  public.studio_staff_record_arrival_adjustment(uuid,text,integer,integer,text,integer,integer,integer,uuid),
  public.studio_owner_rooms()
  from public,anon,authenticated,service_role;
grant execute on function studio.create_package_hold(uuid,uuid,text,uuid,uuid,timestamptz,uuid,boolean,
  text,integer,integer,integer,integer,text,text,text,text),
  studio.package_quote(uuid,text,uuid,uuid,integer,integer,text),
  studio.catalog(),studio.hold_status(uuid),studio.available_slots(uuid,date)
  to service_role;
grant execute on function public.studio_owner_update_package_rate(text,uuid,integer,uuid,uuid),
  public.studio_owner_update_package_rules(text,uuid,integer,integer,integer,integer,integer,integer,uuid,uuid),
  public.studio_owner_update_room_capacity(uuid,integer,integer,uuid),
  public.studio_owner_rooms(),
  public.studio_staff_arrival_quote(uuid,text,integer,integer),
  public.studio_staff_record_arrival_adjustment(uuid,text,integer,integer,text,integer,integer,integer,uuid)
  to authenticated;

do $$
begin
  if to_regprocedure('public.studio_website_staging(text,text,jsonb)') is not null then
    revoke all on function public.studio_website_staging(text,text,jsonb)
      from public,anon,authenticated,service_role;
  end if;
end $$;

do $$
begin
  if exists(select from pg_roles where rolname='studio_dev_checkout') then
    revoke all on function studio.create_hold(
      uuid,uuid,uuid,timestamptz,uuid,boolean,text,integer,text,integer,text,text,text),
      studio.reserve_internal(uuid,uuid,uuid,timestamptz,uuid,boolean,text,integer),
      studio.reserve_internal(uuid,uuid,uuid,timestamptz,uuid,boolean,text,integer,integer)
      from studio_dev_checkout;
    grant execute on function studio.catalog(),studio.hold_status(uuid),studio.room_image(uuid),
      studio.package_quote(uuid,text,uuid,uuid,integer,integer,text),
      studio.create_package_hold(uuid,uuid,text,uuid,uuid,timestamptz,uuid,boolean,
        text,integer,integer,integer,integer,text,text,text,text)
      to studio_dev_checkout;
  end if;
end $$;
