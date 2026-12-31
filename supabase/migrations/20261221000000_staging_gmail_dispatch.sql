alter table studio.sandbox_email_jobs drop constraint sandbox_email_jobs_state_check,
  add constraint sandbox_email_jobs_state_check
    check (state in ('queued','captured','sending','accepted','review','skipped'));

-- The same local limits and priority as the capture worker, with an additional
-- limit from MailApp's actual remaining recipients. Only the staging worker uses this.
create function studio.staging_claim_gmail(p_daily integer,p_remaining integer) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  used integer;
begin
  if p_daily is null or p_daily not between 1 and 100 or p_remaining is null or p_remaining not between 0 and 100 then
    raise exception 'Invalid staging Gmail limit' using errcode='22023';
  end if;
  perform pg_advisory_xact_lock(184091,509);
  update studio.sandbox_email_jobs set state='review',reason='delivery-unverified',lease_until=null
    where state='sending' and lease_until<=clock_timestamp();

  if p_remaining=0 or exists(select from studio.sandbox_email_jobs where state='sending') then return null; end if;
  select count(*) into used from studio.sandbox_email_attempts where started_at>clock_timestamp()-interval '24 hours';
  return studio.sandbox_claim_email(least(p_daily,used+p_remaining));
end $$;

-- An interrupted handoff can be reconciled with its original claim but cannot
-- produce a new send. Google MailApp offers no provider idempotency key.
create function studio.staging_begin_gmail(p_claim uuid,p_revision integer,p_payload jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  message jsonb;
begin
  perform pg_advisory_xact_lock(184091,509);
  if not exists(select from studio.sandbox_email_jobs where claim=p_claim and state='queued') then return null; end if;
  message:=studio.sandbox_prepare_email(p_claim,p_revision,p_payload);
  if message is not null then
    update studio.sandbox_email_jobs set state='sending' where claim=p_claim;
  end if;
  return message;
end $$;

create function studio.staging_finish_gmail(p_claim uuid,p_accepted boolean) returns boolean
language plpgsql security definer set search_path='' as $$
begin
  if p_accepted is null then return false; end if;
  update studio.sandbox_email_jobs set state=case when p_accepted then 'accepted' else 'review' end,
    reason=case when p_accepted then null else 'delivery-unverified' end,lease_until=null
  where claim=p_claim and (state='sending' or state='review' and reason='delivery-unverified');
  if found then return true; end if;
  return p_accepted and exists(select from studio.sandbox_email_jobs where claim=p_claim and state='accepted');
end $$;

revoke execute on function studio.staging_claim_gmail(integer,integer),studio.staging_begin_gmail(uuid,integer,jsonb),
  studio.staging_finish_gmail(uuid,boolean) from public,anon,authenticated,service_role;
grant execute on function studio.staging_claim_gmail(integer,integer),studio.staging_begin_gmail(uuid,integer,jsonb),
  studio.staging_finish_gmail(uuid,boolean) to service_role;
