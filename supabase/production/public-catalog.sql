-- The public site can read this allowlisted projection. No booking or payment RPC is exposed.
create function public.studio_public_catalog() returns jsonb
language sql stable security definer set search_path='' as $catalog$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', room->'id', 'name', room->'name', 'capacity', room->'capacity',
    'description', room->'description', 'images', room->'images',
    'blockedDates', room->'blockedDates', 'slots', room->'slots',
    'offers', (select coalesce(jsonb_agg(jsonb_build_object(
      'code', offer->'code', 'name', offer->'name', 'price', offer->'price',
      'rules', offer->'rules') order by ord), '[]'::jsonb)
      from jsonb_array_elements(room->'offers') with ordinality as items(offer, ord))
  ) order by room->>'name'), '[]'::jsonb) from studio.catalog() as catalog(room)
$catalog$;

create function public.studio_public_room_image(p_image uuid) returns jsonb
language sql stable strict security definer set search_path='' as $image$
  select studio.room_image(p_image)
$image$;

revoke all on function public.studio_public_catalog(), public.studio_public_room_image(uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.studio_public_catalog(), public.studio_public_room_image(uuid)
  to anon, authenticated;
