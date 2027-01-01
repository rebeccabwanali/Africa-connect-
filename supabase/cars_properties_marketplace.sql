-- Zim Connect: Cars and Properties marketplace schema
-- Applied to Supabase project bjgevphfkukvcbtviwam.
create extension if not exists pgcrypto;

create table if not exists public.cars (
 id uuid primary key default gen_random_uuid(),
 owner_id uuid not null references public.profiles(id) on delete cascade,
 make text not null, model text not null,
 year integer not null check(year between 1950 and 2100),
 mileage_km integer not null default 0 check(mileage_km>=0),
 transmission text not null check(transmission in ('Automatic','Manual')),
 fuel text not null check(fuel in ('Petrol','Diesel','Hybrid','Electric')),
 price_usd numeric(12,2) not null check(price_usd>0),
 condition text not null check(condition in ('Used','New','Accident Damaged')),
 town text not null, suburb text not null, description text not null default '',
 photos text[] not null default '{}', whatsapp text not null, seller_name text,
 status text not null default 'pending' check(status in ('pending','active','rejected','hidden','sold')),
 is_admin_listing boolean not null default false, seller_verified boolean not null default false,
 payment_type text not null default 'pro' check(payment_type in ('pro','single')),
 payment_status text not null default 'not_required' check(payment_status in ('not_required','pending','approved','rejected')),
 payment_reference text, payment_proof_url text, admin_note text, expires_at timestamptz,
 owner_joined_at timestamptz, created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 constraint cars_photos_max_8 check(cardinality(photos)<=8)
);

create table if not exists public.properties (
 id uuid primary key default gen_random_uuid(),
 owner_id uuid not null references public.profiles(id) on delete cascade,
 listing_type text not null check(listing_type in ('For Rent','For Sale')),
 property_type text not null check(property_type in ('House','Room','Cottage','Flat','Stand','Shop','Office')),
 title text not null, bedrooms integer not null default 0 check(bedrooms>=0),
 bathrooms integer not null default 0 check(bathrooms>=0),
 price_usd numeric(12,2) not null check(price_usd>0),
 town text not null, suburb text not null,
 water text not null check(water in ('Borehole','Council','Both','None')),
 electricity text not null check(electricity in ('ZESA','Solar','Both')),
 description text not null default '', photos text[] not null default '{}',
 whatsapp text not null, owner_name text,
 status text not null default 'pending' check(status in ('pending','active','rejected','hidden','sold','rented')),
 is_admin_listing boolean not null default false, owner_verified boolean not null default false,
 payment_type text not null default 'pro' check(payment_type in ('pro','single')),
 payment_status text not null default 'not_required' check(payment_status in ('not_required','pending','approved','rejected')),
 payment_reference text, payment_proof_url text, admin_note text, expires_at timestamptz,
 owner_joined_at timestamptz, created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 constraint properties_photos_max_8 check(cardinality(photos)<=8)
);

create index if not exists cars_public_search_idx on public.cars(status,town,price_usd,year desc);
create index if not exists cars_owner_idx on public.cars(owner_id,created_at desc);
create index if not exists properties_public_search_idx on public.properties(status,listing_type,town,price_usd);
create index if not exists properties_owner_idx on public.properties(owner_id,created_at desc);

alter table public.cars enable row level security;
alter table public.properties enable row level security;

drop policy if exists cars_public_owner_admin_read on public.cars;
create policy cars_public_owner_admin_read on public.cars for select to anon,authenticated
using ((status='active' and (expires_at is null or expires_at>now())) or owner_id=(select auth.uid()) or private.is_admin());

drop policy if exists cars_verified_owner_insert on public.cars;
create policy cars_verified_owner_insert on public.cars for insert to authenticated
with check(owner_id=(select auth.uid()) and (private.is_admin() or (status='pending' and exists(select 1 from public.profiles p where p.id=(select auth.uid()) and p.verification_status='approved' and not p.is_banned and p.role in ('seller','provider')))));

drop policy if exists cars_owner_admin_update on public.cars;
create policy cars_owner_admin_update on public.cars for update to authenticated
using(owner_id=(select auth.uid()) or private.is_admin()) with check(owner_id=(select auth.uid()) or private.is_admin());
drop policy if exists cars_owner_admin_delete on public.cars;
create policy cars_owner_admin_delete on public.cars for delete to authenticated using(owner_id=(select auth.uid()) or private.is_admin());

drop policy if exists properties_public_owner_admin_read on public.properties;
create policy properties_public_owner_admin_read on public.properties for select to anon,authenticated
using ((status='active' and (expires_at is null or expires_at>now())) or owner_id=(select auth.uid()) or private.is_admin());

drop policy if exists properties_verified_owner_insert on public.properties;
create policy properties_verified_owner_insert on public.properties for insert to authenticated
with check(owner_id=(select auth.uid()) and (private.is_admin() or (status='pending' and exists(select 1 from public.profiles p where p.id=(select auth.uid()) and p.verification_status='approved' and not p.is_banned and p.role in ('seller','provider')))));

drop policy if exists properties_owner_admin_update on public.properties;
create policy properties_owner_admin_update on public.properties for update to authenticated
using(owner_id=(select auth.uid()) or private.is_admin()) with check(owner_id=(select auth.uid()) or private.is_admin());
drop policy if exists properties_owner_admin_delete on public.properties;
create policy properties_owner_admin_delete on public.properties for delete to authenticated using(owner_id=(select auth.uid()) or private.is_admin());

create or replace function private.guard_vehicle_property_listing()
returns trigger language plpgsql security definer
set search_path=pg_catalog,public,private,auth
as $$
declare
 v_admin boolean:=private.is_admin(); v_verified boolean:=false; v_pro boolean:=false;
 v_count integer:=0; v_user uuid:=auth.uid();
begin
 if tg_op='UPDATE' then
  if not v_admin then
   if old.owner_id<>v_user or new.owner_id<>old.owner_id then raise exception 'You can only edit your own listing'; end if;
   if new.status is distinct from old.status and not ((tg_table_name='cars' and new.status='sold') or (tg_table_name='properties' and new.status in ('sold','rented'))) then raise exception 'Only the owner can mark a listing sold or rented'; end if;
   new.is_admin_listing:=old.is_admin_listing; new.seller_verified:=old.seller_verified; new.owner_verified:=old.owner_verified;
   new.payment_type:=old.payment_type; new.payment_status:=old.payment_status; new.payment_reference:=old.payment_reference;
   new.payment_proof_url:=old.payment_proof_url; new.admin_note:=old.admin_note; new.expires_at:=old.expires_at;
  end if;
  if cardinality(new.photos)>8 then raise exception 'Maximum 8 photos allowed'; end if;
  new.updated_at:=now(); return new;
 end if;
 if cardinality(new.photos)>8 then raise exception 'Maximum 8 photos allowed'; end if;
 if v_admin then
  new.is_admin_listing:=true; new.status:='active'; new.seller_verified:=true; new.owner_verified:=true;
  new.payment_type:='pro'; new.payment_status:='not_required'; new.expires_at:=null;
  select p.created_at into new.owner_joined_at from public.profiles p where p.id=new.owner_id;
  return new;
 end if;
 if new.owner_id<>v_user then raise exception 'Invalid listing owner'; end if;
 select (p.verification_status='approved' and not p.is_banned and p.role in ('seller','provider')) into v_verified from public.profiles p where p.id=v_user;
 if coalesce(v_verified,false) is not true then raise exception 'Waiting for admin approval. Complete ID and selfie verification first.'; end if;
 select exists(select 1 from public.subscriptions s where s.user_id=v_user and s.status='active' and s.expires_at>now()) into v_pro;
 if tg_table_name='cars' then
  select count(*) into v_count from public.cars where owner_id=v_user and status in ('pending','active') and (expires_at is null or expires_at>now());
 else
  select count(*) into v_count from public.properties where owner_id=v_user and status in ('pending','active') and (expires_at is null or expires_at>now());
 end if;
 if v_pro and v_count<5 then
  new.payment_type:='pro'; new.payment_status:='not_required'; new.status:='pending'; new.expires_at:=now()+interval '30 days';
 elsif new.payment_type='single' and v_count=0 then
  new.payment_status:='pending'; new.status:='pending'; new.expires_at:=now()+interval '30 days';
 else
  raise exception 'Cars and houses are not included in the free plan. Upgrade to Pro or submit a $10 single-listing EcoCash payment.';
 end if;
 new.is_admin_listing:=false; new.seller_verified:=true; new.owner_verified:=true; new.admin_note:=null;
 select p.created_at into new.owner_joined_at from public.profiles p where p.id=v_user;
 return new;
end; $$;

drop trigger if exists cars_listing_guard on public.cars;
create trigger cars_listing_guard before insert or update on public.cars for each row execute function private.guard_vehicle_property_listing();
drop trigger if exists properties_listing_guard on public.properties;
create trigger properties_listing_guard before insert or update on public.properties for each row execute function private.guard_vehicle_property_listing();
revoke all on function private.guard_vehicle_property_listing() from public,anon,authenticated;
grant select,insert,update,delete on public.cars,public.properties to authenticated;
grant select on public.cars,public.properties to anon;
