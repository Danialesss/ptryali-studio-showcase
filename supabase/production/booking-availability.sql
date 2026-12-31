-- A timed pause is separate from the release interlocks and the operating calendar.
alter table studio.public_checkout_config
  add column pause_until timestamptz,
  add column pause_reason text,
  add column pause_version uuid not null default gen_random_uuid(),
  add constraint valid_booking_pause check (
    (pause_until is null and pause_reason is null) or
    (pause_until is not null and pause_reason is not null and
      char_length(btrim(pause_reason)) between 1 and 240)
  );

update studio.policy set booking_opens=date '2027-01-05' where booking_opens=date '2027-02-01';

create function public.studio_owner_booking_availability(p_action text, p_expected uuid default null,
  p_minutes integer default null, p_reason text default null) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  cfg studio.public_checkout_config%rowtype;
  opens_at timestamptz;
begin
  perform studio.require_reschedule_owner();
  if p_action='status' then
    select * into strict cfg from studio.public_checkout_config where singleton;
  elsif p_action in ('pause','resume') then
    if p_action='pause' and (p_minutes is null or p_minutes<=0 or p_reason is null
        or p_reason !~ '[^[:space:]]' or char_length(p_reason)>240) then
      raise invalid_parameter_value;
    end if;
    update studio.public_checkout_config set
      pause_until=case when p_action='pause' then clock_timestamp()+make_interval(mins=>p_minutes) end,
      pause_reason=case when p_action='pause' then btrim(p_reason) end,
      pause_version=gen_random_uuid()
    where singleton and pause_version=p_expected returning * into cfg;
    if not found then raise exception 'Booking availability changed' using errcode='P0410'; end if;
  else
    raise invalid_parameter_value;
  end if;
  select ((booking_opens+time '08:00') at time zone 'Asia/Kuala_Lumpur')
    into strict opens_at from studio.policy;
  return jsonb_build_object('version',cfg.pause_version,'opensAt',opens_at,
    'pause',case when cfg.pause_until>clock_timestamp() then
      jsonb_build_object('until',cfg.pause_until,'reason',cfg.pause_reason) end);
end $$;
revoke all on function public.studio_owner_booking_availability(text,uuid,integer,text)
  from public,anon,authenticated,service_role;
grant execute on function public.studio_owner_booking_availability(text,uuid,integer,text) to authenticated;

-- Reuse the original gate, quote and payment flow behind the same public RPC.
alter function public.studio_checkout_gateway(text,text,jsonb) set schema studio;
alter function studio.studio_checkout_gateway(text,text,jsonb) rename to checkout_gateway_core;
revoke all on function studio.checkout_gateway_core(text,text,jsonb) from public,anon,authenticated,service_role;

create function public.studio_checkout_gateway(p_token text,p_action text,p_values jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  cfg studio.public_checkout_config%rowtype;
begin
  if p_action in ('catalog','hold') then
    if p_token is null or p_token !~ '^[a-f0-9]{64}$' then raise insufficient_privilege; end if;
    -- Take the same lock as checkout so a new hold and the owner's pause cannot pass each other.
    select * into cfg from studio.public_checkout_config
      where singleton and checkout_hash=sha256(convert_to(p_token,'UTF8')) for share;
    if not found then raise insufficient_privilege; end if;
    if cfg.pause_until>clock_timestamp() then
      if p_action='catalog' then
        return (select coalesce(jsonb_agg(room || jsonb_build_object('checkoutEnabled',false,'bookingPause',
          jsonb_build_object('until',cfg.pause_until,'reason',cfg.pause_reason)) order by position),'[]'::jsonb)
          from jsonb_array_elements(studio.checkout_gateway_core(p_token,p_action,p_values))
          with ordinality as catalog(room,position));
      end if;
      -- A retry of an existing public hold is safe. Its original data is still checked by the core.
      if not exists(select from studio.public_customer_holds h join studio.bookings b on b.id=h.booking_id
        where b.request_id=(p_values->>'key')::uuid) then
        raise exception 'New bookings temporarily disabled' using errcode='P0414';
      end if;
    end if;
  end if;
  return studio.checkout_gateway_core(p_token,p_action,p_values);
end $$;
revoke all on function public.studio_checkout_gateway(text,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.studio_checkout_gateway(text,text,jsonb) to anon;
notify pgrst, 'reload schema';
