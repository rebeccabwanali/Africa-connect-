-- Zim Connect secure Admin + Seller/Provider Verification
-- Run in Supabase SQL Editor as project owner. Safe to re-run.
create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to anon, authenticated;

alter table public.profiles
 add column if not exists role text not null default 'buyer',
 add column if not exists is_admin boolean not null default false,
 add column if not exists rejection_reason text,
 add column if not exists is_banned boolean not null default false,
 add column if not exists ban_reason text;
alter table public.profiles alter column verification_status set default 'not_submitted';
alter table public.profiles drop constraint if exists profiles_verification_status_check;
alter table public.profiles add constraint profiles_verification_status_check
 check(verification_status in ('not_submitted','pending','approved','rejected'));
alter table public.profiles drop constraint if exists profiles_role_check;
alter table public.profiles add constraint profiles_role_check check(role in ('buyer','seller','provider','admin'));
update public.profiles set verification_status=case when verification_status='verified' then 'approved' when verification_status in ('pending','approved','rejected') then verification_status else 'not_submitted' end;
update public.profiles set is_verified=(verification_status='approved');

create or replace function private.is_admin() returns boolean
language sql stable security definer set search_path=pg_catalog,public,auth as $$
 select exists(select 1 from auth.users u join public.profiles p on p.id=u.id
 where u.id=(select auth.uid()) and lower(u.email)='rebeccabwanali9@gmail.com'
 and p.is_admin=true and p.role='admin');
$$;
revoke all on function private.is_admin() from public;
grant execute on function private.is_admin() to anon,authenticated;

-- Lock all privileged profile fields. A user can only set pending after submitting a pending request.
create or replace function public.protect_profile_security_fields() returns trigger
language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare allow_pending boolean := false;
begin
 if (select auth.uid()) is not null and not private.is_admin() then
  if new.role is distinct from old.role or new.is_admin is distinct from old.is_admin
   or new.rejection_reason is distinct from old.rejection_reason
   or new.is_verified is distinct from old.is_verified
   or new.is_banned is distinct from old.is_banned or new.ban_reason is distinct from old.ban_reason then
   raise exception 'Only the Zim Connect administrator can change roles, bans or verification decisions';
  end if;
  if new.verification_status is distinct from old.verification_status then
   allow_pending := new.verification_status='pending' and new.is_verified=false
    and exists(select 1 from public.seller_verification_requests r where r.seller_id=old.id and r.status='pending');
   if not allow_pending then raise exception 'Only the Zim Connect administrator can approve or reject verification'; end if;
  end if;
 end if;
 return new;
end; $$;
drop trigger if exists protect_profile_security_fields on public.profiles;
create trigger protect_profile_security_fields before update on public.profiles
for each row execute function public.protect_profile_security_fields();

-- Keep the legacy protection trigger, but make it use the new exact-email admin check.
create or replace function public.protect_seller_verification_fields() returns trigger
language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare allow_pending boolean := false;
begin
 if (select auth.uid()) is not null and not private.is_admin() then
  if new.is_verified is distinct from old.is_verified then raise exception 'Only admin can approve verification'; end if;
  if new.verification_status is distinct from old.verification_status then
   allow_pending := new.verification_status='pending' and new.is_verified=false
    and exists(select 1 from public.seller_verification_requests r where r.seller_id=old.id and r.status='pending');
   if not allow_pending then raise exception 'Only admin can approve or reject verification'; end if;
  end if;
 end if;
 return new;
end; $$;
revoke all on function public.protect_profile_security_fields() from public,anon,authenticated;
revoke all on function public.protect_seller_verification_fields() from public,anon,authenticated;

-- Set only this email as admin; reset any other accidental admin flags.
update public.profiles set role='buyer',is_admin=false
where (is_admin=true or role='admin')
and id not in(select id from auth.users where lower(email)='rebeccabwanali9@gmail.com');
insert into public.profiles(id,role,is_admin,account_type,verification_status,is_verified)
select id,'admin',true,'buyer','not_submitted',false from auth.users
where lower(email)='rebeccabwanali9@gmail.com'
on conflict(id) do update set role='admin',is_admin=true,verification_status='not_submitted',is_verified=false,rejection_reason=null;

alter table public.seller_verification_requests
 add column if not exists id_front_path text,
 add column if not exists id_back_path text,
 add column if not exists ecocash_name text,
 add column if not exists ecocash_number text,
 add column if not exists town text,
 add column if not exists suburb text,
 add column if not exists whatsapp text,
 add column if not exists requested_role text not null default 'seller';
alter table public.seller_verification_requests drop constraint if exists seller_verification_requested_role_check;
alter table public.seller_verification_requests add constraint seller_verification_requested_role_check check(requested_role in ('seller','provider'));
update public.seller_verification_requests set id_front_path=coalesce(id_front_path,document_path) where id_front_path is null;

alter table public.seller_verification_requests enable row level security;
drop policy if exists "Admins can review seller verification" on public.seller_verification_requests;
drop policy if exists "Sellers can submit own verification requests" on public.seller_verification_requests;
drop policy if exists "Sellers can update own pending verification request" on public.seller_verification_requests;
drop policy if exists "Sellers can view own verification requests" on public.seller_verification_requests;
drop policy if exists "verification owner reads own request" on public.seller_verification_requests;
drop policy if exists "verification owner submits request" on public.seller_verification_requests;
drop policy if exists "verification owner edits pending request" on public.seller_verification_requests;
drop policy if exists "admin manages verification requests" on public.seller_verification_requests;
create policy "verification owner reads own request" on public.seller_verification_requests
for select to authenticated using(seller_id=(select auth.uid()) or private.is_admin());
create policy "verification owner submits request" on public.seller_verification_requests
for insert to authenticated with check(seller_id=(select auth.uid()) and status='pending' and admin_note is null and reviewed_at is null);
create policy "verification owner edits pending request" on public.seller_verification_requests
for update to authenticated using(seller_id=(select auth.uid()) and status='pending')
with check(seller_id=(select auth.uid()) and status='pending' and admin_note is null and reviewed_at is null);
create policy "admin manages verification requests" on public.seller_verification_requests
for all to authenticated using(private.is_admin()) with check(private.is_admin());

create or replace function public.protect_verification_decision() returns trigger
language plpgsql security definer set search_path=pg_catalog,public,private as $$
begin
 if (select auth.uid()) is not null and not private.is_admin()
  and (new.status is distinct from old.status or new.admin_note is distinct from old.admin_note or new.reviewed_at is distinct from old.reviewed_at)
 then raise exception 'Only admin can approve or reject verification'; end if;
 return new;
end; $$;
drop trigger if exists protect_verification_decision on public.seller_verification_requests;
create trigger protect_verification_decision before update on public.seller_verification_requests
for each row execute function public.protect_verification_decision();
revoke all on function public.protect_verification_decision() from public,anon,authenticated;
revoke all on function public.protect_verification_decision() from public,anon,authenticated;

insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('seller-documents','seller-documents',false,10485760,array['image/jpeg','image/png','image/webp','application/pdf'])
on conflict(id) do update set public=false,file_size_limit=10485760,allowed_mime_types=excluded.allowed_mime_types;
drop policy if exists "seller docs owner upload" on storage.objects;
drop policy if exists "seller docs owner/admin read" on storage.objects;
drop policy if exists "seller docs owner delete" on storage.objects;
create policy "seller docs owner upload" on storage.objects for insert to authenticated
with check(bucket_id='seller-documents' and (storage.foldername(name))[1]=(select auth.uid()::text));
create policy "seller docs owner/admin read" on storage.objects for select to authenticated
using(bucket_id='seller-documents' and ((storage.foldername(name))[1]=(select auth.uid()::text) or private.is_admin()));
create policy "seller docs owner delete" on storage.objects for delete to authenticated
using(bucket_id='seller-documents' and ((storage.foldername(name))[1]=(select auth.uid()::text) or private.is_admin()));

drop policy if exists "Users can create their own profile" on public.profiles;
drop policy if exists "users create own buyer profile" on public.profiles;
create policy "users create own buyer profile" on public.profiles for insert to authenticated
with check(id=(select auth.uid()) and role='buyer' and is_admin=false and verification_status='not_submitted' and is_verified=false);
drop policy if exists "admin profiles read all" on public.profiles;
drop policy if exists "admin profiles update all" on public.profiles;
create policy "admin profiles read all" on public.profiles for select to authenticated using(private.is_admin());
create policy "admin profiles update all" on public.profiles for update to authenticated using(private.is_admin()) with check(private.is_admin());

-- Products: verified sellers only; no banned or pending accounts can list.
drop policy if exists "Anyone can view active products" on public.products;
drop policy if exists "Sellers can create their own products" on public.products;
drop policy if exists "Sellers can update their own products" on public.products;
drop policy if exists "Sellers can delete their own products" on public.products;
drop policy if exists "public sees active verified products" on public.products;
drop policy if exists "approved sellers create products" on public.products;
drop policy if exists "approved sellers update own products" on public.products;
drop policy if exists "sellers delete own products" on public.products;
drop policy if exists "admin products manage" on public.products;
create policy "public sees active verified products" on public.products for select to anon,authenticated
using((is_active=true and exists(select 1 from public.profiles p where p.id=products.seller_id and p.verification_status='approved' and p.is_banned=false)) or seller_id=(select auth.uid()) or private.is_admin());
create policy "approved sellers create products" on public.products for insert to authenticated
with check(seller_id=(select auth.uid()) and exists(select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='seller' and p.verification_status='approved' and p.is_banned=false));
create policy "approved sellers update own products" on public.products for update to authenticated
using(seller_id=(select auth.uid()) or private.is_admin())
with check(private.is_admin() or (seller_id=(select auth.uid()) and exists(select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='seller' and p.verification_status='approved' and p.is_banned=false)));
create policy "sellers delete own products" on public.products for delete to authenticated using(seller_id=(select auth.uid()) or private.is_admin());
create policy "admin products manage" on public.products for all to authenticated using(private.is_admin()) with check(private.is_admin());

-- Services: verified providers only; no banned or pending accounts can list.
drop policy if exists "Anyone can view active services" on public.services;
drop policy if exists "Providers can create own services" on public.services;
drop policy if exists "Providers can update own services" on public.services;
drop policy if exists "Providers can delete own services" on public.services;
drop policy if exists "public sees active verified services" on public.services;
drop policy if exists "approved providers create services" on public.services;
drop policy if exists "approved providers update own services" on public.services;
drop policy if exists "providers delete own services" on public.services;
drop policy if exists "admin services manage" on public.services;
create policy "public sees active verified services" on public.services for select to anon,authenticated
using((is_active=true and exists(select 1 from public.profiles p where p.id=services.provider_id and p.verification_status='approved' and p.is_banned=false)) or provider_id=(select auth.uid()) or private.is_admin());
create policy "approved providers create services" on public.services for insert to authenticated
with check(provider_id=(select auth.uid()) and exists(select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='provider' and p.verification_status='approved' and p.is_banned=false));
create policy "approved providers update own services" on public.services for update to authenticated
using(provider_id=(select auth.uid()) or private.is_admin())
with check(private.is_admin() or (provider_id=(select auth.uid()) and exists(select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='provider' and p.verification_status='approved' and p.is_banned=false)));
create policy "providers delete own services" on public.services for delete to authenticated using(provider_id=(select auth.uid()) or private.is_admin());
create policy "admin services manage" on public.services for all to authenticated using(private.is_admin()) with check(private.is_admin());

create or replace function public.is_africa_connect_admin() returns boolean
language sql stable security invoker set search_path='' as $$ select private.is_admin(); $$;
revoke all on function public.is_africa_connect_admin() from public,anon;
grant execute on function public.is_africa_connect_admin() to authenticated;

create or replace function public.review_seller_verification(p_request_id uuid,p_decision text,p_admin_note text default null)
returns void language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare v_req public.seller_verification_requests%rowtype;
begin
 if not private.is_admin() then raise exception 'Administrator access required'; end if;
 if p_decision not in ('approved','rejected') then raise exception 'Invalid decision'; end if;
 select * into v_req from public.seller_verification_requests where id=p_request_id for update;
 if not found then raise exception 'Application not found'; end if;
 update public.seller_verification_requests set status=p_decision,admin_note=nullif(trim(coalesce(p_admin_note,'')),''),reviewed_at=now() where id=p_request_id;
 update public.profiles set verification_status=p_decision,is_verified=(p_decision='approved'),
  rejection_reason=case when p_decision='rejected' then nullif(trim(coalesce(p_admin_note,'')),'') else null end,
  role=case when p_decision='approved' then v_req.requested_role else role end where id=v_req.seller_id;
 update public.products set seller_verified=(p_decision='approved'),is_active=case when p_decision='approved' then is_active else false end where seller_id=v_req.seller_id;
 update public.services set is_active=case when p_decision='approved' then is_active else false end where provider_id=v_req.seller_id;
end; $$;
revoke all on function public.review_seller_verification(uuid,text,text) from public,anon;
grant execute on function public.review_seller_verification(uuid,text,text) to authenticated;

alter table public.orders add column if not exists delivery_otp text,
 add column if not exists delivery_otp_verified_at timestamptz,
 add column if not exists delivery_fee_status text not null default 'pending',
 add column if not exists delivery_fee_paid_at timestamptz,
 add column if not exists delivery_fee_released_at timestamptz;
alter table public.orders drop constraint if exists orders_delivery_fee_status_check;
alter table public.orders add constraint orders_delivery_fee_status_check check(delivery_fee_status in ('pending','paid','released'));
drop policy if exists "admin orders manage" on public.orders;
create policy "admin orders manage" on public.orders for all to authenticated using(private.is_admin()) with check(private.is_admin());
drop policy if exists "admin subscriptions manage secure" on public.subscriptions;
create policy "admin subscriptions manage secure" on public.subscriptions for all to authenticated using(private.is_admin()) with check(private.is_admin());

create table if not exists public.marketplace_reports(
 id uuid primary key default gen_random_uuid(),
 reporter_id uuid not null references auth.users(id) on delete cascade,
 listing_type text not null check(listing_type in ('product','service','seller','order')),
 listing_id uuid, reason text not null, details text,
 status text not null default 'open' check(status in ('open','reviewing','resolved','dismissed')),
 admin_note text, created_at timestamptz not null default now(), reviewed_at timestamptz
);
alter table public.marketplace_reports enable row level security;
drop policy if exists "users create own reports" on public.marketplace_reports;
drop policy if exists "users view own reports" on public.marketplace_reports;
drop policy if exists "admin manages reports" on public.marketplace_reports;
create policy "users create own reports" on public.marketplace_reports for insert to authenticated
with check(reporter_id=(select auth.uid()) and status='open' and admin_note is null and reviewed_at is null);
create policy "users view own reports" on public.marketplace_reports for select to authenticated
using(reporter_id=(select auth.uid()) or private.is_admin());
create policy "admin manages reports" on public.marketplace_reports for all to authenticated
using(private.is_admin()) with check(private.is_admin());
