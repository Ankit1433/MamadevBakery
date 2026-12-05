-- Run in the approved Mamadev Bakery staging SQL Editor (xioavpiakcvwxumpwvoe).
-- The only permanent changes are paused definitions for missing in-app jobs.
-- Set v_install_missing to false for inspection only. This script never activates
-- or changes existing jobs, edits feature flags, or installs an extension.
begin;
set local row_security = off;
set local lock_timeout = '5s';

do $$
declare
  v_install_missing constant boolean := true;
  v_install_lock boolean := false;
  v_now constant timestamptz := statement_timestamp();
  v_today constant date := (v_now at time zone 'Asia/Kolkata')::date;
  v_schema_ready boolean;
  v_cron_ready boolean;
  v_weekly_due bigint;
  v_birthday_due bigint;
  v_active_weekly boolean;
  v_active_birthday boolean;
  v_spec record;
  v_jobs jsonb := '[]'::jsonb;
  v_existing jsonb;
  v_providers jsonb := '[]'::jsonb;
  v_action text;
  v_job_id bigint;
begin
  v_schema_ready :=
    to_regprocedure('public.generate_due_growth_recurring(integer)') is not null
    and to_regprocedure('public.queue_growth_birthday_reminders(integer)') is not null;
  v_cron_ready := to_regclass('cron.job') is not null
    and exists (select 1 from pg_extension where extname = 'pg_cron');

  if v_schema_ready then
    v_active_weekly := bakery_private.flag('recurring_orders');
    v_active_birthday := bakery_private.flag('birthday_reminders');

    select count(*) into v_weekly_due
    from public.subscriptions
    where active and approved and consented_at is not null
      and next_on <= v_today
      and (next_attempt_at is null or next_attempt_at <= v_now);

    with days as (
      select v_today + day_offset as on_date
      from generate_series(0, 7) offsets(day_offset)
    ), due as (
      select make_date(2000, extract(month from on_date)::integer,
        extract(day from on_date)::integer) as month_day,
        extract(year from on_date)::integer as reminder_year
      from days
      union all
      select date '2000-02-29', extract(year from on_date)::integer
      from days
      where extract(month from on_date) = 2 and extract(day from on_date) = 28
        and extract(month from on_date + 1) = 3
    )
    select count(*) into v_birthday_due
    from due
    join bakery_private.birthday_preferences b on b.reminder_on = due.month_day
    join public.customers c on c.user_id = b.user_id and c.birthday_reminders_opt_in
    where b.last_reminded_year is null or b.last_reminded_year < due.reminder_year;
  end if;

  if v_cron_ready then
    -- Serialize inspection+installation against other Cron writers. If the
    -- editor role lacks this lock, continue with inspection and install nothing.
    if v_install_missing and v_schema_ready then
      begin
        lock table cron.job in share row exclusive mode;
        v_install_lock := true;
      exception when insufficient_privilege or lock_not_available then
        v_install_lock := false;
      end;
    end if;

    for v_spec in
      select * from (values
        ('mamadev-staging-weekly-orders', '*/15 * * * *',
          'select public.generate_due_growth_recurring(20);', 'generate_due_growth_recurring'),
        ('mamadev-staging-birthday-reminders', '20 * * * *',
          'select public.queue_growth_birthday_reminders(100);', 'queue_growth_birthday_reminders')
      ) as wanted(jobname, schedule, command, routine)
    loop
      select coalesce(jsonb_agg(jsonb_build_object(
        'name', jobname, 'schedule', schedule, 'active', active,
        'database', database, 'username', username,
        'matches_reviewed_definition', coalesce(
          jobname = v_spec.jobname and
          schedule = v_spec.schedule and command = v_spec.command and
          database = current_database()::text, false)
      ) order by jobid), '[]'::jsonb)
      into v_existing
      from cron.job
      where jobname = v_spec.jobname or strpos(lower(command), v_spec.routine) > 0;

      if jsonb_array_length(v_existing) > 0 then
        v_action := 'existing_preserved';
      elsif not v_install_missing then
        v_action := 'inspection_only';
      elsif not v_schema_ready then
        v_action := 'missing_bakery_schema';
      elsif not v_install_lock then
        v_action := 'missing_lock_unavailable';
      else
        -- Both calls run in this transaction, so the launcher can only see the
        -- new job after it is already paused. A failure rolls everything back.
        v_job_id := cron.schedule(v_spec.jobname, v_spec.schedule, v_spec.command);
        perform cron.alter_job(v_job_id, active := false);
        if not exists (
          select 1 from cron.job where jobid = v_job_id and active is false
            and jobname = v_spec.jobname and schedule = v_spec.schedule
            and command = v_spec.command and database = current_database()::text
        ) then
          raise exception 'The new in-app Cron job could not be verified paused.';
        end if;
        v_action := 'installed_paused';
      end if;

      v_jobs := v_jobs || jsonb_build_array(jsonb_build_object(
        'name', v_spec.jobname, 'action', v_action, 'existing_jobs', v_existing
      ));
    end loop;

    select coalesce(jsonb_agg(jsonb_build_object(
      'name', jobname, 'schedule', schedule, 'active', active,
      'database', database, 'username', username
    ) order by jobname, jobid), '[]'::jsonb) into v_providers
    from cron.job
    where jobname in (
      'mamadev-staging-payment-reconcile',
      'mamadev-staging-notification-worker'
    );
  end if;

  perform set_config('mamadev_qa.in_app_cron_result', jsonb_build_object(
    'surat_business_date', v_today,
    'scheduler_schema_ready', v_schema_ready,
    'cron_installed', v_cron_ready,
    'install_requested', v_install_missing,
    'weekly_orders', jsonb_build_object('flag', v_active_weekly, 'due_candidates', v_weekly_due),
    'birthday_reminders', jsonb_build_object('flag', v_active_birthday, 'due_candidates', v_birthday_due),
    'in_app_jobs', v_jobs,
    'provider_jobs_unchanged', v_providers
  )::text, false);
end;
$$;

commit;
select current_setting('mamadev_qa.in_app_cron_result')::jsonb as in_app_cron_report;
