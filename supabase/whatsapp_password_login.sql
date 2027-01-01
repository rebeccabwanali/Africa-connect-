create or replace function public.zim_connect_user_id_for_whatsapp(p_whatsapp text)
returns uuid
language sql
security definer
set search_path = public, pg_temp
as $$
  select p.id
  from public.profiles p
  where regexp_replace(coalesce(p.whatsapp, ''), '[^0-9]', '', 'g')
      = regexp_replace(coalesce(p_whatsapp, ''), '[^0-9]', '', 'g')
    and regexp_replace(coalesce(p_whatsapp, ''), '[^0-9]', '', 'g') <> ''
  limit 1;
$$;
revoke all on function public.zim_connect_user_id_for_whatsapp(text) from public, anon, authenticated;
grant execute on function public.zim_connect_user_id_for_whatsapp(text) to service_role;
