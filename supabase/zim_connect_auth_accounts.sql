-- Zim Connect account types, seller shops and buyer addresses.
-- Safe to re-run. Existing orders, payments and product tables are not altered.

alter table public.profiles
  add column if not exists role text not null default 'buyer',
  add column if not exists town text,
  add column if not exists suburb text;

create table if not exists public.shops (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  shop_name text not null,
  whatsapp text not null,
  town text not null,
  suburb text not null,
  address text not null,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.shops enable row level security;
drop policy if exists "Sellers can view own shop" on public.shops;
create policy "Sellers can view own shop" on public.shops for select to authenticated using (user_id = (select auth.uid()));
drop policy if exists "Sellers can create own shop" on public.shops;
create policy "Sellers can create own shop" on public.shops for insert to authenticated with check (user_id = (select auth.uid()) and exists (select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='seller'));
drop policy if exists "Sellers can update own shop" on public.shops;
create policy "Sellers can update own shop" on public.shops for update to authenticated using (user_id = (select auth.uid()) and exists (select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='seller')) with check (user_id = (select auth.uid()) and exists (select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='seller'));
drop policy if exists "Admins can manage shops" on public.shops;
create policy "Admins can manage shops" on public.shops for all to authenticated using (private.is_admin()) with check (private.is_admin());

create table if not exists public.buyer_addresses (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  label text not null default 'Home',
  recipient_name text not null,
  whatsapp text not null,
  town text not null,
  suburb text not null,
  street_address text not null,
  is_default boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.buyer_addresses enable row level security;
drop policy if exists "Buyers manage own addresses" on public.buyer_addresses;
create policy "Buyers manage own addresses" on public.buyer_addresses for all to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

-- One profile per WhatsApp number; existing duplicates were checked before adding this index.
create unique index if not exists profiles_whatsapp_unique_idx
  on public.profiles (regexp_replace(whatsapp, '[^0-9]', '', 'g'))
  where nullif(regexp_replace(coalesce(whatsapp,''), '[^0-9]', '', 'g'),'') is not null;

-- Roles accepted from signup are strictly buyer or seller. Admin is never accepted from client metadata.
create or replace function private.handle_new_zim_connect_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_role text;
  v_account_type text;
  v_name text;
  v_phone text;
  v_town text;
  v_suburb text;
  v_shop_name text;
begin
  v_role := case when new.raw_user_meta_data->>'role' = 'seller' then 'seller' else 'buyer' end;
  v_account_type := case
    when new.raw_user_meta_data->>'account_type' = 'both' then 'both'
    when v_role = 'seller' then 'seller'
    else 'buyer'
  end;
  v_name := coalesce(nullif(trim(new.raw_user_meta_data->>'full_name'),''), new.email);
  v_phone := nullif(trim(new.raw_user_meta_data->>'whatsapp'),'');
  v_town := nullif(trim(new.raw_user_meta_data->>'town'),'');
  v_suburb := nullif(trim(new.raw_user_meta_data->>'suburb'),'');
  insert into public.profiles(id, full_name, account_type, role, whatsapp, country, town, suburb)
  values (new.id, v_name, v_account_type, v_role, v_phone, 'Zimbabwe', v_town, v_suburb)
  on conflict (id) do nothing;

  if v_role = 'seller' then
    v_shop_name := coalesce(nullif(trim(new.raw_user_meta_data->>'shop_name'),''), v_name || '''s Shop');
    insert into public.shops(user_id, shop_name, whatsapp, town, suburb, address)
    values (
      new.id, v_shop_name, coalesce(v_phone,''),
      coalesce(v_town,''), coalesce(v_suburb,''),
      coalesce(nullif(trim(new.raw_user_meta_data->>'shop_address'),''),'')
    )
    on conflict (user_id) do nothing;
  end if;
  return new;
end;
$function$;

drop trigger if exists on_auth_user_created_zim_connect on auth.users;
create trigger on_auth_user_created_zim_connect
after insert on auth.users
for each row execute function private.handle_new_zim_connect_user();
