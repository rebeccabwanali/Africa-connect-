-- SQL applied to Supabase project bjgevphfkukvcbtviwam.
-- Viewing request table and access-control functions.
create table if not exists public.viewing_requests (
 id uuid primary key default gen_random_uuid(),
 buyer_id uuid not null references auth.users(id) on delete cascade,
 listing_type text not null check (listing_type in ('car','house_rent','house_sale')),
 listing_id uuid not null,
 buyer_name text not null,
 buyer_whatsapp text not null,
 preferred_viewing_at timestamptz not null,
 buyer_message text not null default '',
 is_read boolean not null default false,
 commission_amount numeric(12,2),
 admin_notes text,
 status text not null default 'new' check (status in ('new','contacted_buyer','contacted_seller','agreement_signed','viewing_booked','viewed','sold_rented','commission_paid','cancelled','lost')),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now()
);
create index if not exists viewing_requests_created_idx on public.viewing_requests(created_at desc);
create index if not exists viewing_requests_buyer_idx on public.viewing_requests(buyer_id,created_at desc);
create index if not exists viewing_requests_listing_idx on public.viewing_requests(listing_type,listing_id);
alter table public.viewing_requests enable row level security;
revoke all on public.viewing_requests from anon,authenticated;
grant insert (buyer_id,listing_type,listing_id,buyer_name,buyer_whatsapp,preferred_viewing_at,buyer_message) on public.viewing_requests to authenticated;
grant select (id,buyer_id,listing_type,listing_id,buyer_name,buyer_whatsapp,preferred_viewing_at,buyer_message,is_read,status,created_at,updated_at) on public.viewing_requests to authenticated;
drop policy if exists viewing_requests_buyer_insert on public.viewing_requests;
create policy viewing_requests_buyer_insert on public.viewing_requests for insert to authenticated with check ((select auth.uid())=buyer_id and buyer_name<>'' and buyer_whatsapp<>'');
drop policy if exists viewing_requests_buyer_read on public.viewing_requests;
create policy viewing_requests_buyer_read on public.viewing_requests for select to authenticated using ((select auth.uid())=buyer_id);
create or replace function public.admin_viewing_requests()
returns jsonb language plpgsql security definer set search_path=''
as $$
declare result jsonb;
begin
 if not coalesce((select private.is_admin()),false) or lower(coalesce((select auth.jwt()->>'email'),''))<>'rebeccabwanali9@gmail.com' then raise exception 'Not authorized'; end if;
 select coalesce(jsonb_agg(to_jsonb(q) order by q.created_at desc),'[]'::jsonb) into result from (
 select vr.*,case when vr.listing_type='car' then c.make||' '||c.model else p.title end listing_title,
 case when vr.listing_type='car' then c.price_usd else p.price_usd end listing_price,
 case when vr.listing_type='car' then c.town else p.town end listing_town,
 case when vr.listing_type='car' then c.suburb else p.suburb end listing_suburb,
 case when vr.listing_type='car' then c.photos else p.photos end listing_photos,
 case when vr.listing_type='car' then c.owner_id else p.owner_id end seller_id,
 coalesce(cp.full_name,pp.full_name,'Seller') seller_name,coalesce(cp.whatsapp,pp.whatsapp,'') seller_whatsapp
 from public.viewing_requests vr
 left join public.cars c on vr.listing_type='car' and c.id=vr.listing_id
 left join public.properties p on vr.listing_type in ('house_rent','house_sale') and p.id=vr.listing_id
 left join public.profiles cp on cp.id=c.owner_id left join public.profiles pp on pp.id=p.owner_id
 ) q;
 return result;
end; $$;
revoke all on function public.admin_viewing_requests() from public,anon,authenticated;
grant execute on function public.admin_viewing_requests() to authenticated;
create or replace function public.admin_update_viewing_request(p_id uuid,p_status text default null,p_is_read boolean default null,p_commission_amount numeric default null,p_admin_notes text default null)
returns boolean language plpgsql security definer set search_path=''
as $$
begin
 if not coalesce((select private.is_admin()),false) or lower(coalesce((select auth.jwt()->>'email'),''))<>'rebeccabwanali9@gmail.com' then raise exception 'Not authorized'; end if;
 if p_status is not null and p_status not in ('new','contacted_buyer','contacted_seller','agreement_signed','viewing_booked','viewed','sold_rented','commission_paid','cancelled','lost') then raise exception 'Invalid status'; end if;
 update public.viewing_requests set status=coalesce(p_status,status),is_read=coalesce(p_is_read,is_read),commission_amount=coalesce(p_commission_amount,commission_amount),admin_notes=coalesce(p_admin_notes,admin_notes),updated_at=now() where id=p_id;
 return found;
end; $$;
revoke all on function public.admin_update_viewing_request(uuid,text,boolean,numeric,text) from public,anon,authenticated;
grant execute on function public.admin_update_viewing_request(uuid,text,boolean,numeric,text) to authenticated;
create or replace function public.seller_viewing_request_count()
returns integer language plpgsql security definer set search_path=''
as $$
declare n integer;
begin
 if (select auth.uid()) is null then raise exception 'Sign in required'; end if;
 select count(*)::integer into n from public.viewing_requests vr
 where (vr.listing_type='car' and exists(select 1 from public.cars c where c.id=vr.listing_id and c.owner_id=(select auth.uid())))
 or (vr.listing_type in ('house_rent','house_sale') and exists(select 1 from public.properties p where p.id=vr.listing_id and p.owner_id=(select auth.uid())));
 return coalesce(n,0);
end; $$;
revoke all on function public.seller_viewing_request_count() from public,anon;
grant execute on function public.seller_viewing_request_count() to authenticated;
