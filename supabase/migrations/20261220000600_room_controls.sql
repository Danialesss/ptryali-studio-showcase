-- Owner controls use the same room locks and occupancy constraint as checkout.
create table studio.room_setting_changes (
  room_id uuid not null references studio.rooms,
  request_id uuid not null,
  old_rate uuid references studio.packages,
  new_rate uuid not null references studio.packages,
  old_capacity integer not null check (old_capacity>0),
  new_capacity integer not null check (new_capacity>0),
  changed_by uuid not null references studio.dashboard_members,
  changed_at timestamptz not null default clock_timestamp(),
  primary key (room_id,request_id)
);

create table studio.room_closures (
  id uuid primary key,
  starts_at timestamptz not null check (isfinite(starts_at)),
  ends_at timestamptz not null check (isfinite(ends_at) and starts_at<ends_at),
  reason text not null check (char_length(reason) between 1 and 120),
  closed_by uuid not null references studio.dashboard_members,
  closed_at timestamptz not null default clock_timestamp(),
  reopened_by uuid references studio.dashboard_members,
  reopened_at timestamptz,
  check ((reopened_by is null)=(reopened_at is null))
);
alter table studio.inventory add column closure_id uuid references studio.room_closures;
create index room_closure_inventory on studio.inventory(closure_id) where closure_id is not null;
alter table studio.room_setting_changes enable row level security;
alter table studio.room_closures enable row level security;
revoke all on studio.room_setting_changes,studio.room_closures from public,anon,authenticated,service_role;

create function public.studio_owner_rooms() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  cfg studio.policy%rowtype;
  rooms jsonb;
  closures jsonb;
begin
  perform studio.require_reschedule_owner();
  select * into cfg from studio.policy;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',r.id,'name',r.name,'capacity',r.capacity,'rate',p.id,'priceSen',p.price_sen
  ) order by r.name,r.id),'[]'::jsonb) into rooms
  from studio.rooms r left join studio.packages p on p.room_id=r.id and p.active where r.active;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',c.id,'startsAt',c.starts_at,'endsAt',c.ends_at,'reason',c.reason,
    'fullDay',(c.starts_at at time zone 'Asia/Kuala_Lumpur')::time=time '00:00'
      and c.ends_at-c.starts_at=interval '1 day',
    'rooms',(select jsonb_agg(r.name order by r.name,r.id)
      from studio.inventory i join studio.rooms r on r.id=i.room_id where i.closure_id=c.id)
  ) order by c.starts_at,c.id),'[]'::jsonb) into closures
  from studio.room_closures c where c.reopened_at is null and c.ends_at>statement_timestamp();
  return jsonb_build_object('rooms',rooms,'closures',closures,
    'firstDay',cfg.first_session,'lastDay',cfg.last_session,
    'today',(statement_timestamp() at time zone 'Asia/Kuala_Lumpur')::date);
end $$;

create function public.studio_owner_update_room(
  p_room uuid,p_expected_rate uuid,p_expected_capacity integer,p_price integer,p_capacity integer,p_request uuid
) returns boolean language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := studio.require_reschedule_owner();
  r studio.rooms%rowtype;
  rate studio.packages%rowtype;
  prior studio.room_setting_changes%rowtype;
  new_rate uuid;
begin
  if p_request is null or p_price is null or p_price<1 or p_capacity is null or p_capacity<1
    or p_expected_capacity is null then raise exception 'Invalid room settings' using errcode='22023'; end if;
  select * into r from studio.rooms where id=p_room and active for update;
  if not found then raise exception 'Room unavailable' using errcode='22023'; end if;
  select * into prior from studio.room_setting_changes where room_id=p_room and request_id=p_request;
  if found then
    if prior.changed_by<>actor or prior.old_rate is distinct from p_expected_rate
      or prior.old_capacity<>p_expected_capacity or prior.new_capacity<>p_capacity
      or not exists(select from studio.packages where id=prior.new_rate and price_sen=p_price) then
      raise exception 'Request key already used' using errcode='22023';
    end if;
    return true;
  end if;
  select * into rate from studio.packages where room_id=r.id and active for update;
  if rate.id is distinct from p_expected_rate or r.capacity<>p_expected_capacity then
    raise exception 'Room settings changed' using errcode='P0410';
  end if;

  new_rate := rate.id;
  if rate.price_sen is distinct from p_price then
    -- Keep the old rate row because existing quotes and holds refer to it.
    update studio.packages set active=false where id=rate.id;
    insert into studio.packages(room_id,name,price_sen,active)
      values(r.id,coalesce(rate.name,r.name),p_price,true) returning id into new_rate;
  end if;
  if r.capacity<>p_capacity then update studio.rooms set capacity=p_capacity where id=r.id; end if;
  if new_rate is not distinct from rate.id and r.capacity=p_capacity then return false; end if;
  insert into studio.room_setting_changes(room_id,request_id,old_rate,new_rate,old_capacity,new_capacity,changed_by)
    values(r.id,p_request,rate.id,new_rate,r.capacity,p_capacity,actor);
  return true;
end $$;

create function public.studio_owner_close_rooms(
  p_rooms uuid[],p_day date,p_from time,p_until time,p_reason text,p_request uuid
) returns uuid language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := studio.require_reschedule_owner();
  requested uuid[];
  room uuid;
  slot uuid;
  recorded uuid[];
  prior studio.room_closures%rowtype;
  start_at timestamptz;
  end_at timestamptz;
  reason_text text := coalesce(nullif(btrim(p_reason),''),'Owner closure');
begin
  if p_request is null or p_day is null or not isfinite(p_day) or coalesce(cardinality(p_rooms),0)<1
    or array_position(p_rooms,null) is not null or char_length(reason_text)>120
    or reason_text ~ '[[:cntrl:]]'
    or (p_from is null)<>(p_until is null) or p_from>=p_until then
    raise exception 'Invalid closure' using errcode='22023';
  end if;
  select array_agg(distinct u order by u) into requested from unnest(p_rooms) u;
  start_at := (p_day+coalesce(p_from,time '00:00')) at time zone 'Asia/Kuala_Lumpur';
  end_at := (p_day+coalesce(p_until,time '24:00')) at time zone 'Asia/Kuala_Lumpur';

  perform pg_advisory_xact_lock(hashtextextended(p_request::text,731));
  select * into prior from studio.room_closures where id=p_request;
  if found then
    select array_agg(room_id order by room_id) into recorded from studio.inventory where closure_id=p_request;
    if prior.closed_by<>actor or prior.starts_at<>start_at or prior.ends_at<>end_at
      or prior.reason<>reason_text or recorded is distinct from requested then
      raise exception 'Request key already used' using errcode='22023';
    end if;
    return prior.id;
  end if;
  perform from studio.rooms where id=any(requested) order by id for update;
  if (select count(*) from studio.rooms where id=any(requested) and active)<>cardinality(requested) then
    raise exception 'Room unavailable' using errcode='22023';
  end if;
  perform from studio.policy for share;
  if not studio.calendar_day_allowed(p_day,clock_timestamp()) or end_at<=clock_timestamp() then
    raise exception 'Closure falls outside available operating dates' using errcode='22023';
  end if;

  insert into studio.room_closures(id,starts_at,ends_at,reason,closed_by)
    values(p_request,start_at,end_at,reason_text,actor);
  foreach room in array requested loop
    -- block_room expires only elapsed holds. Overlap with any live hold or confirmed
    -- booking, including cleaning time, aborts the entire request for every room.
    slot := studio.block_room(room,start_at,end_at,reason_text);
    update studio.inventory set closure_id=p_request where id=slot;
  end loop;
  return p_request;
end $$;

create function public.studio_owner_reopen_rooms(p_closure uuid) returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := studio.require_reschedule_owner();
  closure studio.room_closures%rowtype;
begin
  select * into closure from studio.room_closures where id=p_closure for update;
  if not found then raise exception 'Closure not found' using errcode='22023'; end if;
  if closure.reopened_at is not null then return false; end if;
  perform from studio.rooms where id in (select room_id from studio.inventory where closure_id=p_closure)
    order by id for update;
  update studio.inventory set state='released' where closure_id=p_closure and state='blocked';
  update studio.room_closures set reopened_at=clock_timestamp(),reopened_by=actor where id=p_closure;
  return true;
end $$;

revoke all on function public.studio_owner_rooms(),
 public.studio_owner_update_room(uuid,uuid,integer,integer,integer,uuid),
 public.studio_owner_close_rooms(uuid[],date,time,time,text,uuid),public.studio_owner_reopen_rooms(uuid)
 from public,anon,authenticated,service_role;
grant execute on function public.studio_owner_rooms(),
 public.studio_owner_update_room(uuid,uuid,integer,integer,integer,uuid),
 public.studio_owner_close_rooms(uuid[],date,time,time,text,uuid),public.studio_owner_reopen_rooms(uuid)
 to authenticated;
