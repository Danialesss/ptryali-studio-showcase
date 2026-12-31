-- Work inherited from verified deposits stays queued across the migration.
alter table studio.public_confirmation_jobs drop constraint public_confirmation_jobs_pkey,
  add column id uuid primary key default gen_random_uuid(),
  alter column booking_id drop not null, add unique(booking_id),
  add column summary_day date unique,
  add column next_attempt_at timestamptz not null default clock_timestamp(),
  add column claim uuid unique,
  add column lease_until timestamptz,
  add column attempts integer not null default 0,
  add column first_attempt_at timestamptz,
  add column payload jsonb,
  add column revision integer,
  add column state text not null default 'queued' check (state in ('queued','sending','accepted','review','skipped')),
  add column reason text,
  add constraint email_job_target check (num_nonnulls(booking_id,summary_day)=1);

create index public_email_due on studio.public_confirmation_jobs(next_attempt_at) where state='queued';
create table studio.public_email_attempts (
  id bigint generated always as identity primary key,
  job_id uuid not null references studio.public_confirmation_jobs,
  started_at timestamptz not null default clock_timestamp()
);
create index public_email_attempt_time on studio.public_email_attempts(started_at);
alter table studio.public_email_attempts enable row level security;
revoke all on studio.public_email_attempts from public,anon,authenticated,service_role;

-- A single studio summary covers the previous Malaysia calendar date.
create function studio.public_schedule_summary(p_send_time time) returns void
language sql security definer set search_path='' as $$
  insert into studio.public_confirmation_jobs(summary_day)
  select local_now::date-1 from studio.policy,
    lateral (select statement_timestamp() at time zone 'Asia/Kuala_Lumpur' local_now) c
  where local_now::time>=p_send_time and local_now::date-1 between booking_opens and last_session
  on conflict(summary_day) do nothing
$$;



create function studio.public_claim_email(p_daily integer) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  now_at timestamptz:=clock_timestamp();
  chosen studio.public_confirmation_jobs%rowtype;
  daily_used integer;
  customer_limit integer;
  summary_today uuid;
  snapshot jsonb;
begin
  if p_daily is null or p_daily not between 1 and 100 then
    raise exception 'Invalid studio email limit' using errcode='22023';
  end if;
  perform pg_advisory_xact_lock(184091,510);
  if exists(select from studio.public_confirmation_jobs where state='queued' and lease_until>now_at) then return null; end if;

  update studio.public_confirmation_jobs j set
    state=case when r.state='released' and j.attempts=0 then 'skipped' else 'review' end,
    reason=case when r.state='released' then 'booking-cancelled'
      when r.starts_at<=now_at then 'session-started' else 'booking-changed' end,
    claim=null,lease_until=null
  from studio.current_reservations r where j.booking_id=r.id and j.state='queued'
    and (r.state<>'confirmed' or r.starts_at<=now_at or (j.revision is not null and r.revision<>j.revision));

  update studio.public_confirmation_jobs set state='review',reason='delivery-unverified',claim=null,lease_until=null
  where state='queued' and (attempts>=4 or first_attempt_at<=now_at-interval '23 hours');

  select count(*) into daily_used from studio.public_email_attempts where started_at>now_at-interval '24 hours';
  if daily_used>=p_daily or (select count(*) from studio.public_email_attempts
      where started_at>now_at-interval '31 days')>=3000 then return null; end if;
  select j.id into summary_today from studio.public_confirmation_jobs j
    join studio.public_email_attempts a on a.job_id=j.id
  where j.summary_day is not null and a.started_at>=date_trunc('day',now_at,'Asia/Kuala_Lumpur')
  order by a.started_at desc,a.id desc limit 1;
  customer_limit:=case when summary_today is null then p_daily-1 else p_daily end;

  select j.* into chosen from studio.public_confirmation_jobs j
    left join studio.current_reservations r on r.id=j.booking_id
  where j.state='queued' and j.next_attempt_at<=now_at and (
    (j.summary_day is not null and (summary_today is null or j.id=summary_today))
    or (j.booking_id is not null and daily_used<customer_limit))
  order by (j.summary_day is null),j.summary_day,r.starts_at,j.queued_at,j.id
  limit 1 for update of j;
  if not found then return null; end if;
  update studio.public_confirmation_jobs set claim=gen_random_uuid(),lease_until=now_at+interval '2 minutes'
    where id=chosen.id returning * into chosen;

  if chosen.booking_id is not null then
    select jsonb_build_object('reference',r.reference,'room',r.room_name,'start',r.starts_at,
      'revision',r.revision,'priceSen',studio.booking_effective_total(r.id),'depositSen',r.deposit_sen,
      'surchargeSen',r.surcharge_sen,
      'balanceSen',greatest(0,studio.booking_effective_total(r.id)-r.deposit_sen-studio.studio_paid(r.id)),
      'additionalPax',coalesce((package.details->>'additionalPax')::integer,b.additional_pax),
      'paxSurchargeSen',coalesce((package.details->>'paxSurchargeSen')::bigint,b.pax_surcharge_sen),
      'method',case t.channel when 'FPX B2C' then 'fpx' else 'qr' end,
      'fullName',g.full_name,'pax',studio.booking_effective_pax(r.id),'email',g.email,
      'acceptedPolicy',terms.content,'package',package.details)
    into snapshot from studio.current_reservations r
    join studio.guest_details g on g.booking_id=r.id
    join studio.bookings b on b.id=r.id
    join studio.public_transactions t on t.booking_id=r.id and t.outcome='confirmed'
    join studio.terms_versions terms on terms.id=b.terms_id
    cross join lateral (select studio.package_booking_details(r.id) details) package
    where r.id=chosen.booking_id;
  elsif chosen.payload is null then
    select coalesce(jsonb_agg(jsonb_build_object('reference',r.reference,'guest',g.full_name,
      'room',r.room_name,'start',r.starts_at,'pax',studio.booking_effective_pax(r.id),
      'priceSen',studio.booking_effective_total(r.id),
      'additionalPax',coalesce((package.details->>'additionalPax')::integer,b.additional_pax),
      'paxSurchargeSen',coalesce((package.details->>'paxSurchargeSen')::bigint,b.pax_surcharge_sen),
      'state',r.state,'onlineSen',r.online_sen,'method',case t.channel when 'FPX B2C' then 'fpx' else 'qr' end,
      'depositSen',r.deposit_sen,'surchargeSen',r.surcharge_sen,
      'email',g.email,'phone',g.phone,
      'balanceSen',greatest(0,studio.booking_effective_total(r.id)-r.deposit_sen-studio.studio_paid(r.id)),
      'package',package.details)
      order by r.starts_at,r.reference),'[]'::jsonb)
    into snapshot from studio.public_transactions t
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

create function studio.public_prepare_email(p_claim uuid,p_revision integer,p_payload jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  job studio.public_confirmation_jobs%rowtype;
  booking studio.current_reservations%rowtype;
begin
  select * into job from studio.public_confirmation_jobs where claim=p_claim and lease_until>clock_timestamp() for update;
  if not found then return null; end if;
  if job.booking_id is not null then
    -- Cancellation and rescheduling serialize on this same booking row.
    perform from studio.bookings where id=job.booking_id for share;
    select * into strict booking from studio.current_reservations where id=job.booking_id;
    if booking.state<>'confirmed' or booking.starts_at<=clock_timestamp() or booking.revision<>p_revision then
      update studio.public_confirmation_jobs set claim=null,lease_until=null where id=job.id;
      return null;
    end if;
  end if;
  update studio.public_confirmation_jobs set attempts=attempts+1,first_attempt_at=coalesce(first_attempt_at,clock_timestamp()),
    payload=coalesce(payload,p_payload),revision=p_revision,lease_until=clock_timestamp()+interval '2 minutes'
  where id=job.id returning payload into p_payload;
  insert into studio.public_email_attempts(job_id) values(job.id);
  return p_payload;
end $$;

create function studio.public_email_progress(p_request uuid) returns jsonb
language sql stable security definer set search_path='' as $$
  select jsonb_build_object('state',j.state,'estimatedDay',case when j.state='queued' and not risk.late then estimate.estimated_day end,
    'atRisk',j.state='queued' and risk.late)
  from studio.current_reservations r join studio.public_confirmation_jobs j on j.booking_id=r.id
  cross join lateral (select case when j.state='queued' then greatest((j.next_attempt_at at time zone 'Asia/Kuala_Lumpur')::date,
      (statement_timestamp() at time zone 'Asia/Kuala_Lumpur')::date +
      greatest(0,((select count(*) from studio.public_email_attempts where started_at>statement_timestamp()-interval '24 hours')+
        (select count(*) from studio.public_confirmation_jobs q join studio.current_reservations s on s.id=q.booking_id
          where q.state='queued' and s.state='confirmed' and s.starts_at>statement_timestamp()
          and (s.starts_at,q.queued_at,q.id)<(r.starts_at,j.queued_at,j.id)))::int/99)) end as estimated_day) estimate
  cross join lateral (select coalesce(estimate.estimated_day>(r.starts_at at time zone 'Asia/Kuala_Lumpur')::date,false)
    or j.next_attempt_at>=r.starts_at as late) risk
  where r.request_id=p_request and r.state='confirmed'
$$;

-- The same local limits and priority as the capture worker, with an additional
-- limit from MailApp's actual remaining recipients. Only the dedicated public mail gateway uses this.
create function studio.public_claim_gmail(p_daily integer,p_remaining integer) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  used integer;
begin
  if p_daily is null or p_daily not between 1 and 100 or p_remaining is null or p_remaining not between 0 and 100 then
    raise exception 'Invalid studio Gmail limit' using errcode='22023';
  end if;
  perform pg_advisory_xact_lock(184091,510);
  update studio.public_confirmation_jobs set state='review',reason='delivery-unverified',lease_until=null
    where state='sending' and lease_until<=clock_timestamp();

  if p_remaining=0 or exists(select from studio.public_confirmation_jobs where state='sending') then return null; end if;
  select count(*) into used from studio.public_email_attempts where started_at>clock_timestamp()-interval '24 hours';
  return studio.public_claim_email(least(p_daily,used+p_remaining));
end $$;

-- An interrupted handoff can be reconciled with its original claim but cannot
-- produce a new send. Google MailApp offers no provider idempotency key.
create function studio.public_begin_gmail(p_claim uuid,p_revision integer,p_payload jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  message jsonb;
begin
  perform pg_advisory_xact_lock(184091,510);
  if not exists(select from studio.public_confirmation_jobs where claim=p_claim and state='queued') then return null; end if;
  message:=studio.public_prepare_email(p_claim,p_revision,p_payload);
  if message is not null then
    update studio.public_confirmation_jobs set state='sending' where claim=p_claim;
  end if;
  return message;
end $$;

create function studio.public_finish_gmail(p_claim uuid,p_accepted boolean) returns boolean
language plpgsql security definer set search_path='' as $$
begin
  if p_accepted is null then return false; end if;
  update studio.public_confirmation_jobs set state=case when p_accepted then 'accepted' else 'review' end,
    reason=case when p_accepted then null else 'delivery-unverified' end,lease_until=null
  where claim=p_claim and (state='sending' or state='review' and reason='delivery-unverified');
  if found then return true; end if;
  return p_accepted and exists(select from studio.public_confirmation_jobs where claim=p_claim and state='accepted');
end $$;


create or replace function studio.public_confirmation_status(p_request uuid) returns jsonb
language sql stable security definer set search_path='' as $$
  select studio.public_email_progress(p_request)
$$;

revoke execute on function studio.public_schedule_summary(time),studio.public_claim_email(integer),
  studio.public_prepare_email(uuid,integer,jsonb),studio.public_email_progress(uuid),studio.public_claim_gmail(integer,integer),
  studio.public_begin_gmail(uuid,integer,jsonb),studio.public_finish_gmail(uuid,boolean)
  from public,anon,authenticated,service_role;
