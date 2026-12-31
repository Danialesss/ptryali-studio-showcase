-- Store bounded studio photos with their metadata so a replacement is atomic.
alter table studio.rooms add column description text not null default ''
  check (char_length(description)<=700);

create table studio.room_images (
  id uuid primary key,
  room_id uuid not null references studio.rooms,
  mime text not null check (mime in ('image/jpeg','image/png','image/webp')),
  content bytea not null check (octet_length(content) between 1 and 524288),
  added_at timestamptz not null default clock_timestamp()
);
create index room_image_order on studio.room_images(room_id,added_at,id);
alter table studio.room_images enable row level security;
revoke all on studio.room_images from public,anon,authenticated,service_role;

create function studio.room_image_ids(p_room uuid) returns jsonb
language sql stable set search_path='' as $$
  select coalesce(jsonb_agg(id order by added_at,id),'[]'::jsonb)
  from studio.room_images where room_id=p_room
$$;
revoke all on function studio.room_image_ids(uuid) from public,anon,authenticated,service_role;

create function studio.room_image(p_image uuid) returns jsonb
language sql stable security definer set search_path='' as $$
  select jsonb_build_object('mime',i.mime,'data',replace(encode(i.content,'base64'),chr(10),''))
  from studio.room_images i join studio.rooms r on i.room_id=r.id
  where i.id=p_image and r.active
$$;
revoke all on function studio.room_image(uuid) from public,anon,authenticated,service_role;
grant execute on function studio.room_image(uuid) to service_role;
do $$
begin
  if exists(select from pg_roles where rolname='studio_dev_checkout') then
    grant execute on function studio.room_image(uuid) to studio_dev_checkout;
  end if;
end $$;

create function public.studio_owner_room_description(p_room uuid,p_previous text,p_description text)
returns boolean language plpgsql security definer set search_path='' as $$
declare previous text;
begin
  perform studio.require_reschedule_owner();
  if p_description is null or char_length(p_description)>700 then
    raise exception 'Invalid description' using errcode='22023';
  end if;
  select description into previous from studio.rooms where id=p_room and active for update;
  if not found then raise exception 'Room unavailable' using errcode='22023'; end if;
  if previous=btrim(p_description) then return true; end if;
  if previous is distinct from p_previous then
    raise exception 'Description changed' using errcode='P0410';
  end if;
  update studio.rooms set description=btrim(p_description) where id=p_room;
  return true;
end $$;

create function public.studio_owner_save_room_image(
  p_room uuid,p_replaces uuid,p_image uuid,p_mime text,p_data text
) returns uuid language plpgsql security definer set search_path='' as $$
declare
  raw bytea;
  previous studio.room_images%rowtype;
begin
  perform studio.require_reschedule_owner();
  if p_image is null or p_image=p_replaces or p_mime is null
    or p_mime not in ('image/jpeg','image/png','image/webp')
    or p_data is null or octet_length(p_data) not between 16 and 699052 then
    raise exception 'Invalid image' using errcode='22023';
  end if;
  raw := decode(p_data,'base64');
  if octet_length(raw) not between 12 and 524288 or not (
    (p_mime='image/jpeg' and substring(raw,1,3)=decode('ffd8ff','hex'))
    or (p_mime='image/png' and substring(raw,1,8)=decode('89504e470d0a1a0a','hex'))
    or (p_mime='image/webp' and substring(raw,1,4)=convert_to('RIFF','UTF8')
      and substring(raw,9,4)=convert_to('WEBP','UTF8'))) then
    raise exception 'Invalid image' using errcode='22023';
  end if;
  perform from studio.rooms where id=p_room and active for update;
  if not found then raise exception 'Room unavailable' using errcode='22023'; end if;
  select * into previous from studio.room_images where id=p_image;
  if found then
    if previous.room_id=p_room and previous.mime=p_mime and previous.content=raw then return p_image; end if;
    raise exception 'Image changed' using errcode='P0410';
  end if;
  if p_replaces is null then
    if (select count(*) from studio.room_images where room_id=p_room)>=5 then
      raise exception 'Photo limit reached' using errcode='P0411';
    end if;
    insert into studio.room_images(id,room_id,mime,content) values(p_image,p_room,p_mime,raw);
  else
    update studio.room_images set id=p_image,mime=p_mime,content=raw where id=p_replaces and room_id=p_room;
    if not found then raise exception 'Image changed' using errcode='P0410'; end if;
  end if;
  return p_image;
end $$;

create function public.studio_owner_delete_room_image(p_room uuid,p_image uuid)
returns boolean language plpgsql security definer set search_path='' as $$
begin
  perform studio.require_reschedule_owner();
  perform from studio.rooms where id=p_room and active for update;
  if not found then raise exception 'Room unavailable' using errcode='22023'; end if;
  delete from studio.room_images where room_id=p_room and id=p_image;
  return found;
end $$;

create function public.studio_owner_room_image(p_image uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
  perform studio.require_reschedule_owner();
  return studio.room_image(p_image);
end $$;

revoke all on function public.studio_owner_room_description(uuid,text,text),
  public.studio_owner_save_room_image(uuid,uuid,uuid,text,text),
  public.studio_owner_delete_room_image(uuid,uuid),public.studio_owner_room_image(uuid)
  from public,anon,authenticated,service_role;
grant execute on function public.studio_owner_room_description(uuid,text,text),
  public.studio_owner_save_room_image(uuid,uuid,uuid,text,text),
  public.studio_owner_delete_room_image(uuid,uuid),public.studio_owner_room_image(uuid)
  to authenticated;

create or replace function studio.catalog() returns setof jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'id', r.id, 'name', r.name, 'capacity', r.capacity, 'theme', r.theme, 'description', r.description, 'images', studio.room_image_ids(r.id),
    'fees', jsonb_build_object('fpxSen',cfg.fpx_sen,'qrBasisPoints',cfg.qr_basis_points),
    'blockedDates', (select coalesce(jsonb_agg((c.starts_at at time zone 'Asia/Kuala_Lumpur')::date order by c.starts_at),'[]'::jsonb)
      from studio.room_closures c join studio.inventory i on i.closure_id=c.id
      where i.room_id=r.id and i.state='blocked'
        and (c.starts_at at time zone 'Asia/Kuala_Lumpur')::time=time '00:00'
        and c.ends_at-c.starts_at=interval '1 day'),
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

create or replace function public.studio_owner_rooms() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  cfg studio.policy%rowtype;
  rooms jsonb;
  closures jsonb;
begin
  perform studio.require_reschedule_owner();
  select * into cfg from studio.policy;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',r.id,'name',r.name,'capacity',r.capacity,'rate',p.id,'priceSen',p.price_sen,
    'description',r.description,'images',studio.room_image_ids(r.id)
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
