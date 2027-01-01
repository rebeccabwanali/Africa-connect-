-- Zim Connect: seven-day seller trial
-- New profiles receive a 7-day trial. Existing profiles receive the trial window
-- from the time this migration is applied.
alter table public.profiles
  add column if not exists trial_started_at timestamptz not null default now(),
  add column if not exists trial_ends_at timestamptz not null default (now() + interval '7 days');

create or replace function private.seller_access_active(p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, auth, private
as $$
  select exists (
    select 1
    from public.profiles p
    join auth.users u on u.id = p.id
    where p.id = p_user_id
      and (
        (lower(u.email) = 'rebeccabwanali9@gmail.com' and p.is_admin = true and p.role = 'admin')
        or p.trial_ends_at > now()
        or exists (
          select 1 from public.subscriptions s
          where s.user_id = p_user_id
            and s.status = 'active'
            and s.expires_at > now()
        )
      )
  );
$$;

create or replace function private.suppress_expired_seller_notifications()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if exists (
    select 1 from public.profiles p
    where p.id = new.user_id and p.role in ('seller','provider')
  ) and not private.seller_access_active(new.user_id) then
    return null;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_suppress_expired_seller_notifications on public.user_notifications;
create trigger trg_suppress_expired_seller_notifications
before insert on public.user_notifications
for each row execute function private.suppress_expired_seller_notifications();

drop policy if exists "approved sellers create products" on public.products;
create policy "approved sellers create products" on public.products
for insert to authenticated
with check (
  seller_id = (select auth.uid())
  and private.seller_access_active((select auth.uid()))
  and exists (
    select 1 from public.profiles p
    where p.id = (select auth.uid())
      and p.role = 'seller'
      and p.verification_status = 'approved'
      and p.is_banned = false
  )
);

drop policy if exists "approved providers create services" on public.services;
create policy "approved providers create services" on public.services
for insert to authenticated
with check (
  provider_id = (select auth.uid())
  and private.seller_access_active((select auth.uid()))
  and exists (
    select 1 from public.profiles p
    where p.id = (select auth.uid())
      and p.role = 'provider'
      and p.verification_status = 'approved'
      and p.is_banned = false
  )
);

create or replace function private.guard_vehicle_property_listing()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private, auth
as $function$
declare
  v_admin boolean := private.is_admin();
  v_verified boolean := false;
  v_pro boolean := false;
  v_trial boolean := false;
  v_count integer := 0;
  v_user uuid := auth.uid();
  v_trial_end timestamptz;
begin
  if tg_op = 'UPDATE' then
    if not v_admin then
      if old.owner_id <> v_user or new.owner_id <> old.owner_id then
        raise exception 'You can only edit your own listing';
      end if;
      if new.status is distinct from old.status and not (
        (tg_table_name = 'cars' and new.status = 'sold')
        or (tg_table_name = 'properties' and new.status in ('sold','rented'))
      ) then
        raise exception 'Only the owner can mark a listing sold or rented';
      end if;
      new.is_admin_listing := old.is_admin_listing;
      new.seller_verified := old.seller_verified;
      new.owner_verified := old.owner_verified;
      new.payment_type := old.payment_type;
      new.payment_status := old.payment_status;
      new.payment_reference := old.payment_reference;
      new.payment_proof_url := old.payment_proof_url;
      new.admin_note := old.admin_note;
      new.expires_at := old.expires_at;
    end if;
    if cardinality(new.photos) > 8 then raise exception 'Maximum 8 photos allowed'; end if;
    new.updated_at := now();
    return new;
  end if;

  if cardinality(new.photos) > 8 then raise exception 'Maximum 8 photos allowed'; end if;

  if v_admin then
    new.is_admin_listing := true;
    new.status := 'active';
    new.seller_verified := true;
    new.owner_verified := true;
    new.payment_type := 'pro';
    new.payment_status := 'not_required';
    new.expires_at := null;
    select p.created_at into new.owner_joined_at from public.profiles p where p.id = new.owner_id;
    return new;
  end if;

  if new.owner_id <> v_user then raise exception 'Invalid listing owner'; end if;

  select (p.verification_status = 'approved' and not p.is_banned and p.role in ('seller','provider')),
         p.trial_ends_at
    into v_verified, v_trial_end
    from public.profiles p where p.id = v_user;
  if coalesce(v_verified,false) is not true then
    raise exception 'Waiting for admin approval. Complete ID and selfie verification first.';
  end if;

  v_trial := coalesce(v_trial_end > now(), false);
  select exists (
    select 1 from public.subscriptions s
    where s.user_id = v_user and s.status = 'active' and s.expires_at > now()
  ) into v_pro;

  if tg_table_name = 'cars' then
    select count(*) into v_count from public.cars
    where owner_id = v_user and status in ('pending','active') and (expires_at is null or expires_at > now());
  else
    select count(*) into v_count from public.properties
    where owner_id = v_user and status in ('pending','active') and (expires_at is null or expires_at > now());
  end if;

  if (v_pro or v_trial) and v_count < 5 then
    new.payment_type := case when v_pro then 'pro' else 'trial' end;
    new.payment_status := 'not_required';
    new.status := 'pending';
    new.expires_at := case when v_pro then now() + interval '30 days' else v_trial_end end;
  elsif new.payment_type = 'single' and v_count = 0 then
    new.payment_status := 'pending';
    new.status := 'pending';
    new.expires_at := now() + interval '30 days';
  else
    raise exception 'Your 7-day free selling trial has ended. Activate Pro or submit a $10 single-listing EcoCash payment to list a car or house.';
  end if;

  new.is_admin_listing := false;
  new.seller_verified := true;
  new.owner_verified := true;
  new.admin_note := null;
  select p.created_at into new.owner_joined_at from public.profiles p where p.id = v_user;
  return new;
end;
$function$;

-- Prevent ordinary users from extending or resetting their own trial.
create or replace function private.guard_profile_trial_fields()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if not private.is_admin() then
    new.trial_started_at := old.trial_started_at;
    new.trial_ends_at := old.trial_ends_at;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_guard_profile_trial_fields on public.profiles;
create trigger trg_guard_profile_trial_fields
before update on public.profiles
for each row execute function private.guard_profile_trial_fields();

-- Start the free week when the seller/provider is approved, not while waiting
-- for the administrator to review their ID and selfie.
create or replace function public.review_seller_verification(
  p_request_id uuid,
  p_decision text,
  p_admin_note text default null
)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $function$
declare
  v_req public.seller_verification_requests%rowtype;
begin
  if not private.is_admin() then raise exception 'Administrator access required'; end if;
  if p_decision not in ('approved','rejected') then raise exception 'Invalid decision'; end if;

  select * into v_req
  from public.seller_verification_requests
  where id = p_request_id
  for update;

  if not found then raise exception 'Application not found'; end if;

  update public.seller_verification_requests
  set status = p_decision,
      admin_note = nullif(trim(coalesce(p_admin_note,'')),''),
      reviewed_at = now()
  where id = p_request_id;

  update public.profiles
  set verification_status = p_decision,
      is_verified = (p_decision = 'approved'),
      rejection_reason = case when p_decision = 'rejected' then nullif(trim(coalesce(p_admin_note,'')),'') else null end,
      role = case when p_decision = 'approved' then v_req.requested_role else role end,
      trial_started_at = case when p_decision = 'approved' and verification_status is distinct from 'approved' then now() else trial_started_at end,
      trial_ends_at = case when p_decision = 'approved' and verification_status is distinct from 'approved' then now() + interval '7 days' else trial_ends_at end
  where id = v_req.seller_id;

  update public.products
  set seller_verified = (p_decision = 'approved'),
      is_active = case when p_decision = 'approved' then is_active else false end
  where seller_id = v_req.seller_id;

  update public.services
  set is_active = case when p_decision = 'approved' then is_active else false end
  where provider_id = v_req.seller_id;
end;
$function$;

-- Hide products and services from public browsing when the seller's trial or
-- paid subscription has ended. Owners and administrators retain access.
drop policy if exists "public sees active verified products" on public.products;
create policy "public sees active verified products" on public.products
for select to anon, authenticated
using (
  (
    is_active = true
    and private.seller_access_active(seller_id)
    and exists (
      select 1 from public.profiles p
      where p.id = products.seller_id
        and p.verification_status = 'approved'
        and p.is_banned = false
    )
  )
  or seller_id = (select auth.uid())
  or private.is_admin()
);

drop policy if exists "public sees active verified services" on public.services;
create policy "public sees active verified services" on public.services
for select to anon, authenticated
using (
  (
    is_active = true
    and private.seller_access_active(provider_id)
    and exists (
      select 1 from public.profiles p
      where p.id = services.provider_id
        and p.verification_status = 'approved'
        and p.is_banned = false
    )
  )
  or provider_id = (select auth.uid())
  or private.is_admin()
);
