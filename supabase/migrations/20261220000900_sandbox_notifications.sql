-- Work inherited from verified deposits stays queued across the migration.
alter table studio.sandbox_confirmation_jobs rename to sandbox_email_jobs;
alter table studio.sandbox_email_jobs drop constraint sandbox_confirmation_jobs_pkey,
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
  add column state text not null default 'queued' check (state in ('queued','captured','review','skipped')),
  add column reason text,
  add constraint email_job_target check (num_nonnulls(booking_id,summary_day)=1);

create index sandbox_email_due on studio.sandbox_email_jobs(next_attempt_at) where state='queued';
create table studio.sandbox_email_attempts (
  id bigint generated always as identity primary key,
  job_id uuid not null references studio.sandbox_email_jobs,
  started_at timestamptz not null default clock_timestamp()
);
create index sandbox_email_attempt_time on studio.sandbox_email_attempts(started_at);
alter table studio.sandbox_email_attempts enable row level security;
revoke all on studio.sandbox_email_attempts from public,anon,authenticated,service_role;

-- A single sandbox summary covers the previous Malaysia calendar date.
create function studio.sandbox_schedule_summary(p_send_time time) returns void
language sql security definer set search_path='' as $$
  insert into studio.sandbox_email_jobs(summary_day)
  select local_now::date-1 from studio.policy,
    lateral (select statement_timestamp() at time zone 'Asia/Kuala_Lumpur' local_now) c
  where local_now::time>=p_send_time and local_now::date-1 between booking_opens and last_session
  on conflict(summary_day) do nothing
$$;

-- Serialize claims and use rolling limits so crossing a time-zone boundary cannot double the budget.
create function studio.sandbox_claim_email(p_daily integer) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  now_at timestamptz := clock_timestamp();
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

  update studio.sandbox_email_jobs j set state=case when r.state='released' and j.attempts=0 then 'skipped' else 'review' end,
    reason=case when r.state='released' then 'booking-cancelled' when r.starts_at<=now_at then 'session-started' else 'booking-changed' end,
    claim=null,lease_until=null
  from studio.current_reservations r where j.booking_id=r.id and j.state='queued'
    and (r.state<>'confirmed' or r.starts_at<=now_at or (j.revision is not null and r.revision<>j.revision));

  update studio.sandbox_email_jobs set state='review',reason='delivery-unverified',claim=null,lease_until=null
  where state='queued' and (attempts>=4 or first_attempt_at<=now_at-interval '23 hours');

  select count(*) into daily_used from studio.sandbox_email_attempts where started_at>now_at-interval '24 hours';
  if daily_used>=p_daily or (select count(*) from studio.sandbox_email_attempts
      where started_at>now_at-interval '31 days')>=3000 then return null; end if;
  select j.id into summary_today from studio.sandbox_email_jobs j join studio.sandbox_email_attempts a on a.job_id=j.id
  where j.summary_day is not null and a.started_at>=date_trunc('day',now_at,'Asia/Kuala_Lumpur')
  order by a.started_at desc,a.id desc limit 1;
  customer_limit:=case when summary_today is null then p_daily-1 else p_daily end;

  select j.* into chosen from studio.sandbox_email_jobs j left join studio.current_reservations r on r.id=j.booking_id
  where j.state='queued' and j.next_attempt_at<=now_at and (
    (j.summary_day is not null and (summary_today is null or j.id=summary_today))
    or (j.booking_id is not null and daily_used<customer_limit))
  order by (j.summary_day is null),j.summary_day,r.starts_at,j.queued_at,j.id limit 1 for update of j;
  if not found then return null; end if;
  update studio.sandbox_email_jobs set claim=gen_random_uuid(),lease_until=now_at+interval '2 minutes'
    where id=chosen.id returning * into chosen;

  if chosen.booking_id is not null then
    select jsonb_build_object('reference',r.reference,'room',r.room_name,'start',r.starts_at,'revision',r.revision,
      'priceSen',r.price_sen,'depositSen',r.deposit_sen,'surchargeSen',r.surcharge_sen,
      'balanceSen',greatest(0,r.price_sen-r.deposit_sen-studio.studio_paid(r.id)),
      'method',b.method,'fullName',g.full_name,'pax',g.pax,'email',g.email,'acceptedPolicy',terms.content)
    into snapshot from studio.current_reservations r join studio.guest_details g on g.booking_id=r.id
    join studio.bookings b on b.id=r.id join studio.terms_versions terms on terms.id=b.terms_id
    where r.id=chosen.booking_id;
  elsif chosen.payload is null then
    select coalesce(jsonb_agg(jsonb_build_object('reference',r.reference,'guest',g.full_name,'room',r.room_name,
      'start',r.starts_at,'pax',g.pax,'state',r.state,'onlineSen',r.online_sen,'method',b.method,
      'depositSen',r.deposit_sen,'surchargeSen',r.surcharge_sen,'email',g.email,'phone',g.phone,
      'balanceSen',greatest(0,r.price_sen-r.deposit_sen-studio.studio_paid(r.id))) order by r.starts_at,r.reference),'[]'::jsonb)
    into snapshot from studio.sandbox_transactions t join studio.current_reservations r on r.id=t.booking_id
    join studio.guest_details g on g.booking_id=r.id
    join studio.bookings b on b.id=r.id
    where t.outcome='confirmed' and t.verified_at>=chosen.summary_day::timestamp at time zone 'Asia/Kuala_Lumpur'
      and t.verified_at<(chosen.summary_day+1)::timestamp at time zone 'Asia/Kuala_Lumpur';
  end if;
  return jsonb_build_object('id',chosen.id,'token',chosen.claim,'summaryDay',chosen.summary_day,
    'snapshot',snapshot,'payload',chosen.payload);
end $$;

-- Freeze the payload and log every transport attempt, including ambiguous failures.
create function studio.sandbox_prepare_email(p_claim uuid,p_revision integer,p_payload jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  job studio.sandbox_email_jobs%rowtype;
  booking studio.current_reservations%rowtype;
begin
  select * into job from studio.sandbox_email_jobs where claim=p_claim and lease_until>clock_timestamp() for update;
  if not found then return null; end if;
  if job.booking_id is not null then
    -- Cancellation and rescheduling serialize on this same booking row.
    perform from studio.bookings where id=job.booking_id for share;
    select * into strict booking from studio.current_reservations where id=job.booking_id;
    if booking.state<>'confirmed' or booking.starts_at<=clock_timestamp() or booking.revision<>p_revision then
      update studio.sandbox_email_jobs set claim=null,lease_until=null where id=job.id;
      return null;
    end if;
  end if;
  update studio.sandbox_email_jobs set attempts=attempts+1,first_attempt_at=coalesce(first_attempt_at,clock_timestamp()),
    payload=coalesce(payload,p_payload),revision=p_revision,lease_until=clock_timestamp()+interval '2 minutes'
  where id=job.id returning payload into p_payload;
  insert into studio.sandbox_email_attempts(job_id) values(job.id);
  return p_payload;
end $$;

create function studio.sandbox_finish_email(p_claim uuid,p_result text) returns void
language sql security definer set search_path='' as $$
  update studio.sandbox_email_jobs set claim=null,lease_until=null,
    state=case when p_result='captured' then 'captured'
      when p_result='retry' and attempts<4 then 'queued' else 'review' end,
    reason=case when p_result='captured' then null when p_result='template' then 'template-unavailable'
      when p_result='retry' and attempts<4 then 'retrying' else 'delivery-unverified' end,
    next_attempt_at=clock_timestamp()+case attempts when 1 then interval '1 minute'
      when 2 then interval '5 minutes' else interval '30 minutes' end
  where claim=p_claim and p_result in ('captured','retry','template')
$$;

create function studio.sandbox_email_progress(p_request uuid) returns jsonb
language sql stable security definer set search_path='' as $$
  select jsonb_build_object('state',j.state,'estimatedDay',case when j.state='queued' and not risk.late then estimate.estimated_day end,
    'atRisk',j.state='queued' and risk.late)
  from studio.current_reservations r join studio.sandbox_email_jobs j on j.booking_id=r.id
  cross join lateral (select case when j.state='queued' then greatest((j.next_attempt_at at time zone 'Asia/Kuala_Lumpur')::date,
      (statement_timestamp() at time zone 'Asia/Kuala_Lumpur')::date +
      greatest(0,((select count(*) from studio.sandbox_email_attempts where started_at>statement_timestamp()-interval '24 hours')+
        (select count(*) from studio.sandbox_email_jobs q join studio.current_reservations s on s.id=q.booking_id
          where q.state='queued' and s.state='confirmed' and s.starts_at>statement_timestamp()
          and (s.starts_at,q.queued_at,q.id)<(r.starts_at,j.queued_at,j.id)))::int/99)) end as estimated_day) estimate
  cross join lateral (select coalesce(estimate.estimated_day>(r.starts_at at time zone 'Asia/Kuala_Lumpur')::date,false)
    or j.next_attempt_at>=r.starts_at as late) risk
  where r.request_id=p_request and r.state='confirmed'
$$;

create function public.studio_owner_sandbox_emails() returns jsonb
language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
  perform studio.require_reschedule_owner();
  select coalesce(jsonb_agg(jsonb_build_object('id',j.id,'state',j.state,
    'reason',case when j.state='queued' and (studio.sandbox_email_progress(b.request_id)->>'atRisk')::boolean
      then 'at-risk' else j.reason end,'summaryDay',j.summary_day,
    'reference',b.reference,'payload',case when j.state='captured' then j.payload end)
    order by (j.state='review') desc,j.queued_at desc,j.id),'[]'::jsonb)
  into result from (select * from studio.sandbox_email_jobs order by (state='review') desc,queued_at desc,id limit 25) j
  left join studio.bookings b on b.id=j.booking_id;
  return result;
end $$;

revoke execute on function studio.sandbox_schedule_summary(time),studio.sandbox_claim_email(integer),
  studio.sandbox_prepare_email(uuid,integer,jsonb),studio.sandbox_finish_email(uuid,text),studio.sandbox_email_progress(uuid),
  public.studio_owner_sandbox_emails() from public,anon,authenticated,service_role;
grant execute on function studio.sandbox_schedule_summary(time),studio.sandbox_claim_email(integer),
  studio.sandbox_prepare_email(uuid,integer,jsonb),studio.sandbox_finish_email(uuid,text),studio.sandbox_email_progress(uuid) to service_role;
grant execute on function public.studio_owner_sandbox_emails() to authenticated;


-- Continue enqueuing the customer email in the verified-payment transaction.
create or replace function studio.sandbox_record_payment(p_order uuid,p_bill text,p_transactions jsonb) returns void
language plpgsql security definer set search_path='' as $$
declare
  b studio.bookings%rowtype;
  i studio.inventory%rowtype;
  tx record;
  result text;
begin
  select book.* into b from studio.bookings book join studio.sandbox_bills s on s.booking_id=book.id
    where book.reference=p_order and s.bill_code=p_bill for update of book;
  if not found then return; end if;
  perform from studio.rooms where id=b.room_id for update;
  select * into strict i from studio.inventory where id=b.id for update;
  for tx in select * from jsonb_to_recordset(p_transactions) as t(invoice text,amount integer,channel text,currency text) loop
    result:=case
      when tx.amount<>b.online_sen or tx.channel<>'FPX B2C' or tx.currency<>'MYR' then 'quote-mismatch'
      when jsonb_array_length(p_transactions)>1 or exists(select from studio.sandbox_transactions t
        where t.booking_id=b.id) then 'duplicate-payment'
      when i.state<>'held' or i.expires_at<=clock_timestamp() then 'expired-hold'
      else 'confirmed' end;
    insert into studio.sandbox_transactions(invoice,booking_id,amount_sen,channel,currency,outcome)
      values(tx.invoice,b.id,tx.amount,tx.channel,tx.currency,result) on conflict(invoice) do nothing;
    if found and result='confirmed' then
      update studio.inventory set state='confirmed' where id=i.id;
      insert into studio.sandbox_email_jobs(booking_id) values(b.id);
    end if;
  end loop;
end $$;
