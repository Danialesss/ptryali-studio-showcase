-- Only expose the current offer and open starts, never customer details.
create function studio.catalog() returns setof jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'id', r.id, 'name', r.name, 'capacity', r.capacity, 'theme', r.theme,
    'rate', p.id, 'price', p.price_sen, 'terms', t.id, 'content', t.content,
    'quotes', (select jsonb_object_agg(m, jsonb_build_object(
      'deposit', deposit, 'fee', surcharge, 'online', deposit+surcharge,
      'balance', p.price_sen-deposit))
      from unnest(array['fpx','qr']) m cross join lateral studio.quote(p.price_sen,m)
      where surcharge is not null),
    'slots', (select coalesce(jsonb_object_agg(day::text, times),'{}'::jsonb)
      from (select cfg.first_session+n as day,
          jsonb_agg(to_char(s.starts_at at time zone 'Asia/Kuala_Lumpur','HH24:MI')
            order by s.starts_at) times
        from generate_series(0,cfg.last_session-cfg.first_session) n
        cross join lateral studio.available_slots(r.id,cfg.first_session+n) s
        group by n) days))
  from studio.rooms r join studio.packages p on p.room_id=r.id
    cross join studio.policy cfg join studio.terms_versions t on t.id=cfg.terms_id
  where r.active and p.active order by r.name
$$;

-- The private request UUID is a bearer secret. Never include it in links or receipts.
create function studio.hold_status(p_request uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('reference', b.reference, 'room', b.room_name,
    'start', to_char(i.starts_at at time zone 'Asia/Kuala_Lumpur','DD Mon YYYY HH24:MI'),
    'online', b.online_sen, 'balance', b.balance_sen, 'fee', b.surcharge_sen,
    'seconds', case when i.state='held' then
      greatest(0, ceil(extract(epoch from i.expires_at-statement_timestamp()))) else 0 end)
  from studio.bookings b join studio.inventory i using(id)
  where b.request_id=p_request
$$;
revoke execute on function studio.catalog(), studio.hold_status(uuid)
  from public, anon, authenticated;
grant execute on function studio.catalog(), studio.hold_status(uuid) to service_role;
