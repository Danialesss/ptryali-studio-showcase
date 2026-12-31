-- Expose only two narrowly scoped operations. The JWT supplies the actor.
create function public.studio_staff_day(p_day date)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := auth.uid();
  schedule jsonb;
begin
  schedule := studio.dashboard_day(actor,p_day);
  return schedule || jsonb_build_object('canCancel', exists (
    select 1 from studio.cancellation_staff where user_id=actor and active
  ));
end
$$;

create function public.studio_staff_cancel(p_reference uuid,p_channel text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := auth.uid();
begin
  perform from studio.dashboard_members where user_id=actor and active for share;
  if not found then raise exception 'Access denied' using errcode='42501'; end if;
  return studio.cancel_customer_booking(p_reference,actor,p_channel);
end
$$;

revoke all on function public.studio_staff_day(date), public.studio_staff_cancel(uuid,text)
  from public,anon,authenticated,service_role;
grant execute on function public.studio_staff_day(date), public.studio_staff_cancel(uuid,text)
  to authenticated;
