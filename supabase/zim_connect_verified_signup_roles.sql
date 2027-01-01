-- Zim Connect: verified email signup + protected Buyer/Seller/Both/Admin roles.
-- Apply in Supabase SQL Editor. Does not alter orders, payments, products, services or delivery fee tables.

alter table public.profiles
  add column if not exists email_verified boolean not null default false,
  add column if not exists can_buy boolean not null default true,
  add column if not exists can_sell boolean not null default false,
  add column if not exists town text,
  add column if not exists suburb text;
alter table public.profiles drop constraint if exists profiles_role_check;
alter table public.profiles add constraint profiles_role_check
  check (role in ('buyer','seller','both','provider','admin'));
update public.admin_settings
set admin_email=lower(trim('rebeccabwanali9@gmail.com')),updated_at=now()
where id=true;

create or replace function private.sync_zim_connect_email_verified()
returns trigger language plpgsql security definer set search_path=''
as $$
declare v_admin_email text; v_verified boolean;
begin
  v_verified := new.email_confirmed_at is not null;
  select lower(trim(admin_email)) into v_admin_email from public.admin_settings where id=true;
  insert into public.profiles(id,full_name,email,email_verified,role,account_type,is_admin,can_buy,can_sell,whatsapp,country,town,suburb)
  values(new.id,coalesce(nullif(trim(new.raw_user_meta_data->>'full_name'),''),new.email),
    lower(new.email),v_verified,
    case when v_verified and lower(new.email)=v_admin_email then 'admin' else 'buyer' end,
    case when v_verified and lower(new.email)=v_admin_email then 'both' else 'buyer' end,
    (v_verified and lower(new.email)=v_admin_email),true,
    (v_verified and lower(new.email)=v_admin_email),
    nullif(trim(new.raw_user_meta_data->>'whatsapp'),''),coalesce(new.raw_user_meta_data->>'country','Zimbabwe'),
    nullif(trim(new.raw_user_meta_data->>'town'),''),nullif(trim(new.raw_user_meta_data->>'suburb'),''))
  on conflict(id) do update set email=excluded.email,email_verified=excluded.email_verified,
    role=case when excluded.email_verified and lower(excluded.email)=v_admin_email then 'admin'
      when lower(excluded.email)<>v_admin_email and public.profiles.role='admin' then 'buyer' else public.profiles.role end,
    account_type=case when excluded.email_verified and lower(excluded.email)=v_admin_email then 'both'
      when lower(excluded.email)<>v_admin_email and public.profiles.role='admin' then 'buyer' else public.profiles.account_type end,
    is_admin=(excluded.email_verified and lower(excluded.email)=v_admin_email),
    can_buy=case when excluded.email_verified and lower(excluded.email)=v_admin_email then true else public.profiles.can_buy end,
    can_sell=case when excluded.email_verified and lower(excluded.email)=v_admin_email then true
      when lower(excluded.email)<>v_admin_email then false else public.profiles.can_sell end;
  return new;
end; $$;
drop trigger if exists zim_connect_email_verified_sync on auth.users;
create trigger zim_connect_email_verified_sync after insert or update of email_confirmed_at,email on auth.users
for each row execute function private.sync_zim_connect_email_verified();

create or replace function public.protect_profile_security_fields()
returns trigger language plpgsql security definer
set search_path=pg_catalog,public,private,auth
as $$
declare v_setup boolean:=coalesce(current_setting('app.zc_account_setup',true),'')='on';
begin
  if tg_op='INSERT' then
    if (select auth.uid()) is not null then
      if new.id<>(select auth.uid()) then raise exception 'You can only create your own profile'; end if;
      new.role:='buyer'; new.account_type:='buyer'; new.is_admin:=false;
      new.email_verified:=false; new.can_buy:=true; new.can_sell:=false;
    end if;
    return new;
  end if;
  if (select auth.uid()) is not null and not private.is_admin() then
    if new.email_verified is distinct from old.email_verified or new.role is distinct from old.role
      or new.account_type is distinct from old.account_type or new.is_admin is distinct from old.is_admin
      or new.can_buy is distinct from old.can_buy or new.can_sell is distinct from old.can_sell
      or new.rejection_reason is distinct from old.rejection_reason
      or new.is_verified is distinct from old.is_verified or new.is_banned is distinct from old.is_banned
      or new.ban_reason is distinct from old.ban_reason then
      if not v_setup then raise exception 'Only verified account setup or an administrator can change account permissions'; end if;
    end if;
    if v_setup and not exists(select 1 from auth.users u where u.id=old.id and u.email_confirmed_at is not null) then
      raise exception 'Verify your email before activating your account';
    end if;
  end if;
  return new;
end; $$;
drop trigger if exists protect_profile_security_fields on public.profiles;
create trigger protect_profile_security_fields before insert or update on public.profiles
for each row execute function public.protect_profile_security_fields();

create or replace function private.sync_my_admin_role_impl()
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,auth
as $$
declare v_email text; v_admin_email text; v_verified boolean;
begin
  select lower(email),email_confirmed_at is not null into v_email,v_verified from auth.users where id=auth.uid();
  select lower(trim(admin_email)) into v_admin_email from public.admin_settings where id=true;
  if v_email is null or not coalesce(v_verified,false) or v_admin_email is null or v_email<>v_admin_email then
    return jsonb_build_object('is_admin',false);
  end if;
  perform set_config('app.zc_account_setup','on',true);
  update public.profiles set role='admin',is_admin=true,email_verified=true,can_buy=true,can_sell=true,account_type='both'
    where id=auth.uid();
  return jsonb_build_object('is_admin',true,'role','admin','can_buy',true,'can_sell',true);
end; $$;
revoke all on function private.sync_my_admin_role_impl() from public,anon;
grant execute on function private.sync_my_admin_role_impl() to authenticated;
create or replace function public.sync_my_admin_role()
returns jsonb language sql security invoker set search_path=pg_catalog,public,auth
as $$ select private.sync_my_admin_role_impl(); $$;
revoke all on function public.sync_my_admin_role() from public,anon;
grant execute on function public.sync_my_admin_role() to authenticated;

create or replace function private.finish_zim_connect_signup_impl(
  p_role text,p_shop_name text,p_shop_town text,p_shop_suburb text,p_shop_address text
) returns jsonb language plpgsql security definer set search_path=pg_catalog,public,auth
as $$
declare v_user auth.users%rowtype; v_admin_email text; v_whatsapp text;
begin
  select * into v_user from auth.users where id=auth.uid();
  if v_user.id is null then raise exception 'Please sign in to continue'; end if;
  if v_user.email_confirmed_at is null then raise exception 'Verify your email before choosing an account type'; end if;
  select lower(trim(admin_email)) into v_admin_email from public.admin_settings where id=true;
  if lower(v_user.email)=v_admin_email then
    perform set_config('app.zc_account_setup','on',true);
    update public.profiles set role='admin',is_admin=true,email_verified=true,can_buy=true,can_sell=true,account_type='both'
      where id=v_user.id;
    return jsonb_build_object('role','admin','can_buy',true,'can_sell',true);
  end if;
  if p_role not in ('buyer','seller','both') then raise exception 'Choose Buyer, Seller, or Both'; end if;
  if p_role in ('seller','both') and (nullif(trim(p_shop_name),'') is null or nullif(trim(p_shop_town),'') is null
    or nullif(trim(p_shop_suburb),'') is null or nullif(trim(p_shop_address),'') is null) then
    raise exception 'Complete all shop details to continue';
  end if;
  select whatsapp into v_whatsapp from public.profiles where id=v_user.id;
  perform set_config('app.zc_account_setup','on',true);
  update public.profiles set role=p_role,account_type=p_role,email_verified=true,is_admin=false,
    can_buy=(p_role in ('buyer','both')),can_sell=(p_role in ('seller','both')) where id=v_user.id;
  if p_role in ('seller','both') then
    insert into public.shops(user_id,shop_name,whatsapp,town,suburb,address,is_active)
    values(v_user.id,trim(p_shop_name),coalesce(v_whatsapp,''),trim(p_shop_town),trim(p_shop_suburb),trim(p_shop_address),true)
    on conflict(user_id) do update set shop_name=excluded.shop_name,whatsapp=excluded.whatsapp,
      town=excluded.town,suburb=excluded.suburb,address=excluded.address,updated_at=now(),is_active=true;
  end if;
  return jsonb_build_object('role',p_role,'can_buy',(p_role in ('buyer','both')),'can_sell',(p_role in ('seller','both')));
end; $$;
revoke all on function private.finish_zim_connect_signup_impl(text,text,text,text,text) from public,anon;
grant execute on function private.finish_zim_connect_signup_impl(text,text,text,text,text) to authenticated;
create or replace function public.finish_zim_connect_signup(
  p_role text,p_shop_name text default null,p_shop_town text default null,p_shop_suburb text default null,p_shop_address text default null
) returns jsonb language sql security invoker set search_path=pg_catalog,public,auth
as $$ select private.finish_zim_connect_signup_impl(p_role,p_shop_name,p_shop_town,p_shop_suburb,p_shop_address); $$;
revoke all on function public.finish_zim_connect_signup(text,text,text,text,text) from public,anon;
grant execute on function public.finish_zim_connect_signup(text,text,text,text,text) to authenticated;

update public.profiles p set email=lower(u.email),email_verified=(u.email_confirmed_at is not null),
  role=case when u.email_confirmed_at is not null and lower(u.email)=(select lower(admin_email) from public.admin_settings where id=true)
    then 'admin' when p.role='admin' then 'buyer' else p.role end,
  is_admin=(u.email_confirmed_at is not null and lower(u.email)=(select lower(admin_email) from public.admin_settings where id=true)),
  can_buy=case when lower(u.email)=(select lower(admin_email) from public.admin_settings where id=true) then true else p.can_buy end,
  can_sell=case when lower(u.email)=(select lower(admin_email) from public.admin_settings where id=true) then true else p.can_sell end,
  account_type=case when lower(u.email)=(select lower(admin_email) from public.admin_settings where id=true) then 'both' else p.account_type end
from auth.users u where u.id=p.id;

-- Persist and protect the completed-onboarding flag so a user can resume after verifying later.
alter table public.profiles add column if not exists account_setup_completed boolean not null default false;
create or replace function public.protect_profile_security_fields()
returns trigger language plpgsql security definer set search_path=pg_catalog,public,private,auth
as $$
declare v_setup boolean:=coalesce(current_setting('app.zc_account_setup',true),'')='on';
begin
 if tg_op='INSERT' then
  if (select auth.uid()) is not null then
   if new.id<>(select auth.uid()) then raise exception 'You can only create your own profile'; end if;
   new.role:='buyer'; new.account_type:='buyer'; new.is_admin:=false;
   new.email_verified:=false; new.account_setup_completed:=false; new.can_buy:=true; new.can_sell:=false;
  end if; return new;
 end if;
 if (select auth.uid()) is not null and not private.is_admin() then
  if new.email_verified is distinct from old.email_verified or new.account_setup_completed is distinct from old.account_setup_completed
   or new.role is distinct from old.role or new.account_type is distinct from old.account_type
   or new.is_admin is distinct from old.is_admin or new.can_buy is distinct from old.can_buy
   or new.can_sell is distinct from old.can_sell or new.rejection_reason is distinct from old.rejection_reason
   or new.is_verified is distinct from old.is_verified or new.is_banned is distinct from old.is_banned
   or new.ban_reason is distinct from old.ban_reason then
   if not v_setup then raise exception 'Only verified account setup or an administrator can change account permissions'; end if;
  end if;
  if v_setup and not exists(select 1 from auth.users u where u.id=old.id and u.email_confirmed_at is not null) then
   raise exception 'Verify your email before activating your account';
  end if;
 end if; return new;
end; $$;

-- Admin setup is complete immediately on verified-email recognition.
create or replace function private.sync_my_admin_role_impl()
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,auth
as $$
declare v_email text; v_admin_email text; v_verified boolean;
begin
 select lower(email),email_confirmed_at is not null into v_email,v_verified from auth.users where id=auth.uid();
 select lower(trim(admin_email)) into v_admin_email from public.admin_settings where id=true;
 if v_email is null or not coalesce(v_verified,false) or v_admin_email is null or v_email<>v_admin_email then
  return jsonb_build_object('is_admin',false);
 end if;
 perform set_config('app.zc_account_setup','on',true);
 update public.profiles set role='admin',is_admin=true,email_verified=true,account_setup_completed=true,
  can_buy=true,can_sell=true,account_type='both' where id=auth.uid();
 return jsonb_build_object('is_admin',true,'role','admin','can_buy',true,'can_sell',true);
end; $$;

create or replace function private.finish_zim_connect_signup_impl(
 p_role text,p_shop_name text,p_shop_town text,p_shop_suburb text,p_shop_address text
) returns jsonb language plpgsql security definer set search_path=pg_catalog,public,auth
as $$
declare v_user auth.users%rowtype; v_admin_email text; v_whatsapp text;
begin
 select * into v_user from auth.users where id=auth.uid();
 if v_user.id is null then raise exception 'Please sign in to continue'; end if;
 if v_user.email_confirmed_at is null then raise exception 'Verify your email before choosing an account type'; end if;
 select lower(trim(admin_email)) into v_admin_email from public.admin_settings where id=true;
 if lower(v_user.email)=v_admin_email then
  perform set_config('app.zc_account_setup','on',true);
  update public.profiles set role='admin',is_admin=true,email_verified=true,account_setup_completed=true,
   can_buy=true,can_sell=true,account_type='both' where id=v_user.id;
  return jsonb_build_object('role','admin','can_buy',true,'can_sell',true);
 end if;
 if p_role not in ('buyer','seller','both') then raise exception 'Choose Buyer, Seller, or Both'; end if;
 if p_role in ('seller','both') and (nullif(trim(p_shop_name),'') is null or nullif(trim(p_shop_town),'') is null
  or nullif(trim(p_shop_suburb),'') is null or nullif(trim(p_shop_address),'') is null) then
  raise exception 'Complete all shop details to continue';
 end if;
 select whatsapp into v_whatsapp from public.profiles where id=v_user.id;
 perform set_config('app.zc_account_setup','on',true);
 update public.profiles set role=p_role,account_type=p_role,email_verified=true,account_setup_completed=true,
  is_admin=false,can_buy=(p_role in ('buyer','both')),can_sell=(p_role in ('seller','both')) where id=v_user.id;
 if p_role in ('seller','both') then
  insert into public.shops(user_id,shop_name,whatsapp,town,suburb,address,is_active)
  values(v_user.id,trim(p_shop_name),coalesce(v_whatsapp,''),trim(p_shop_town),trim(p_shop_suburb),trim(p_shop_address),true)
  on conflict(user_id) do update set shop_name=excluded.shop_name,whatsapp=excluded.whatsapp,
   town=excluded.town,suburb=excluded.suburb,address=excluded.address,updated_at=now(),is_active=true;
 end if;
 return jsonb_build_object('role',p_role,'can_buy',(p_role in ('buyer','both')),'can_sell',(p_role in ('seller','both')));
end; $$;

-- Keep the email-confirmation trigger in sync with the resumable onboarding flag.
create or replace function private.sync_zim_connect_email_verified()
returns trigger language plpgsql security definer set search_path=''
as $$
declare v_admin_email text; v_verified boolean; v_is_admin boolean;
begin
 v_verified:=new.email_confirmed_at is not null;
 select lower(trim(admin_email)) into v_admin_email from public.admin_settings where id=true;
 v_is_admin:=v_verified and lower(new.email)=v_admin_email;
 insert into public.profiles(id,full_name,email,email_verified,account_setup_completed,role,account_type,is_admin,can_buy,can_sell,whatsapp,country,town,suburb)
 values(new.id,coalesce(nullif(trim(new.raw_user_meta_data->>'full_name'),''),new.email),lower(new.email),
  v_verified,v_is_admin,case when v_is_admin then 'admin' else 'buyer' end,
  case when v_is_admin then 'both' else 'buyer' end,v_is_admin,true,v_is_admin,
  nullif(trim(new.raw_user_meta_data->>'whatsapp'),''),coalesce(new.raw_user_meta_data->>'country','Zimbabwe'),
  nullif(trim(new.raw_user_meta_data->>'town'),''),nullif(trim(new.raw_user_meta_data->>'suburb'),''))
 on conflict(id) do update set email=excluded.email,email_verified=excluded.email_verified,
  account_setup_completed=case when excluded.is_admin then true else public.profiles.account_setup_completed end,
  role=case when excluded.is_admin then 'admin' when lower(excluded.email)<>v_admin_email and public.profiles.role='admin' then 'buyer' else public.profiles.role end,
  account_type=case when excluded.is_admin then 'both' when lower(excluded.email)<>v_admin_email and public.profiles.role='admin' then 'buyer' else public.profiles.account_type end,
  is_admin=excluded.is_admin,
  can_buy=case when excluded.is_admin then true else public.profiles.can_buy end,
  can_sell=case when excluded.is_admin then true when lower(excluded.email)<>v_admin_email then false else public.profiles.can_sell end;
 return new;
end; $$;
update public.profiles p set account_setup_completed=true
from auth.users u where u.id=p.id and u.email_confirmed_at is not null
 and (p.role='admin' or p.account_type in ('buyer','seller','both'));
