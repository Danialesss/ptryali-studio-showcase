-- Internal helpers are callable only by the migration owner.
create function studio.candidates(p_room uuid, p_day date)
returns table(starts_at timestamptz)
language sql stable set search_path = '' as $$
  select s at time zone 'Asia/Kuala_Lumpur'
  from studio.operating_windows w
  cross join lateral generate_series(
    w.local_day + w.opens, w.local_day + w.closes - interval '40 minutes',
    interval '40 minutes') as s
  where w.room_id = p_room and w.local_day = p_day
$$;

-- Development rounding proposal: integer sen, half up. No defaults for either channel.
create function studio.quote(p_price integer, p_method text)
returns table(deposit bigint, surcharge bigint)
language sql stable set search_path = '' as $$
  select d, case p_method when 'fpx' then fpx_sen::bigint
                          when 'qr' then (d * qr_basis_points + 5000) / 10000 end
  from studio.policy, lateral (select (p_price::bigint * 30 + 50) / 100 as d) q
  where p_price > 0
$$;

create function studio.available_slots(p_room uuid, p_day date)
returns table(starts_at timestamptz, ends_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select c.starts_at, c.starts_at + interval '30 minutes'
  from studio.candidates(p_room, p_day) c
  where c.starts_at > statement_timestamp()
    and exists (select from studio.rooms where id = p_room and active)
    and exists (select from studio.packages where room_id = p_room and active)
    and exists (select from studio.policy)
    and not exists (
      select from studio.inventory i where i.room_id = p_room
        and i.state in ('held','confirmed','blocked')
        and (i.state <> 'held' or i.expires_at > statement_timestamp())
        and tstzrange(i.starts_at,i.occupied_until,'[)') &&
            tstzrange(c.starts_at,c.starts_at + interval '40 minutes','[)')
    )
  order by c.starts_at
$$;

create function studio.expire_holds(p_room uuid) returns integer
language plpgsql security definer set search_path = '' as $$
declare
  n integer;
  as_of timestamptz;
begin
  perform from studio.rooms where id = p_room for update;
  as_of := clock_timestamp();
  update studio.inventory set state = 'expired'
    where room_id = p_room and state = 'held' and expires_at <= as_of;
  get diagnostics n = row_count;
  return n;
end
$$;

-- Replays return the original ID, even after expiry. They never extend a hold.
-- Expected price is a stale-quote check only. The package row supplies the actual price.
create function studio.create_hold(
  p_request uuid, p_room uuid, p_package uuid, p_start timestamptz,
  p_terms uuid, p_accepted boolean, p_method text, p_expected_price integer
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
begin
  if p_accepted is not true or p_request is null or p_start is null or not isfinite(p_start)
    or p_method is null or p_method not in ('fpx','qr') then
    raise exception 'invalid request or terms not accepted' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_request::text, 0));
  select * into prior from studio.bookings where request_id = p_request;
  if found then
    if row(prior.room_id, prior.package_id, prior.method, prior.terms_id, prior.price_sen)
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
  select * into amounts from studio.quote(pkg.price_sen, p_method);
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
      terms_id,accepted_at,method,price_sen,deposit_sen,surcharge_sen)
    values (reservation,p_request,p_room,p_package,room_label,pkg.name,
      p_terms,ts,p_method,pkg.price_sen,amounts.deposit,amounts.surcharge);
  return reservation;
end
$$;

create function studio.block_room(p_room uuid, p_from timestamptz, p_until timestamptz, p_reason text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  block_id uuid;
begin
  perform studio.expire_holds(p_room);
  if p_from is null or p_until is null or p_from >= p_until or p_until <= clock_timestamp()
    or nullif(btrim(p_reason),'') is null then
    raise exception 'invalid block' using errcode = '22023';
  end if;
  insert into studio.inventory(room_id, state, starts_at, occupied_until, block_reason)
    values (p_room, 'blocked', p_from, p_until, p_reason) returning id into block_id;
  return block_id;
end
$$;

revoke execute on all functions in schema studio from public, anon, authenticated, service_role;
grant usage on schema studio to service_role;
grant execute on function studio.available_slots(uuid,date), studio.expire_holds(uuid),
  studio.create_hold(uuid,uuid,uuid,timestamptz,uuid,boolean,text,integer),
  studio.block_room(uuid,timestamptz,timestamptz,text) to service_role;
