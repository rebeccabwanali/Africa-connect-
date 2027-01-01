create schema if not exists private;
create table if not exists private.zim_connect_login_attempts (
 attempt_key text primary key,
 window_started_at timestamptz not null default now(),
 attempts integer not null default 1
);
revoke all on schema private from public, anon, authenticated;
revoke all on table private.zim_connect_login_attempts from public, anon, authenticated;
create or replace function public.zim_connect_allow_whatsapp_login(p_attempt_key text)
returns boolean language plpgsql security definer set search_path=private,public,pg_temp as $$
declare v_attempts integer;
begin
 insert into private.zim_connect_login_attempts(attempt_key,window_started_at,attempts) values(p_attempt_key,now(),1)
 on conflict(attempt_key) do update
 set attempts=case when private.zim_connect_login_attempts.window_started_at<now()-interval '15 minutes' then 1 else private.zim_connect_login_attempts.attempts+1 end,
 window_started_at=case when private.zim_connect_login_attempts.window_started_at<now()-interval '15 minutes' then now() else private.zim_connect_login_attempts.window_started_at end
 returning attempts into v_attempts;
 return v_attempts<=8;
end; $$;
revoke all on function public.zim_connect_allow_whatsapp_login(text) from public,anon,authenticated;
grant execute on function public.zim_connect_allow_whatsapp_login(text) to service_role;