-- Run in the existing Mamadev Bakery staging SQL Editor after migrations.
-- All four jobs are installed paused. Rerunning this file pauses them again.
-- HTTP jobs look up their credentials in Vault at runtime.
begin;

select cron.alter_job(
  cron.schedule('mamadev-staging-payment-reconcile', '* * * * *', $job$
    select net.http_post(
      url := 'https://xioavpiakcvwxumpwvoe.supabase.co/functions/v1/razorpay-checkout',
      body := '{"action":"reconcile"}'::jsonb,
      headers := jsonb_build_object(
        'Content-Type', 'application/json',
        'x-bakery-reconcile-secret', secret.decrypted_secret
      ),
      timeout_milliseconds := 120000
    )
    from vault.decrypted_secrets secret
    where secret.name = 'mamadev_staging_razorpay_reconcile'
      and length(secret.decrypted_secret) between 32 and 256;
  $job$),
  active := false
);

select cron.alter_job(
  cron.schedule('mamadev-staging-notification-worker', '* * * * *', $job$
    select net.http_post(
      url := 'https://xioavpiakcvwxumpwvoe.supabase.co/functions/v1/bakery-notifications',
      body := '{}'::jsonb,
      headers := jsonb_build_object(
        'Content-Type', 'application/json',
        'x-bakery-notification-secret', secret.decrypted_secret
      ),
      timeout_milliseconds := 120000
    )
    from vault.decrypted_secrets secret
    where secret.name = 'mamadev_staging_notification_worker'
      and length(secret.decrypted_secret) between 32 and 256;
  $job$),
  active := false
);

select cron.alter_job(
  cron.schedule('mamadev-staging-weekly-orders', '*/15 * * * *',
    'select public.generate_due_growth_recurring(20);'),
  active := false
);

select cron.alter_job(
  cron.schedule('mamadev-staging-birthday-reminders', '20 * * * *',
    'select public.queue_growth_birthday_reminders(100);'),
  active := false
);

commit;

select jobname, schedule, active
from cron.job
where jobname in (
  'mamadev-staging-payment-reconcile', 'mamadev-staging-notification-worker',
  'mamadev-staging-weekly-orders', 'mamadev-staging-birthday-reminders'
)
order by jobname;
