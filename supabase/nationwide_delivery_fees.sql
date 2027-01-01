-- Zim Connect nationwide delivery fees (USD)
-- Run against project bjgevphfkukvcbtviwam.

create table if not exists public.delivery_fees (
 id uuid primary key default gen_random_uuid(),
 fee_code text not null unique,
 origin_town text,
 destination_town text,
 fee_type text not null check (fee_type in ('collection','same_suburb','same_town','nearby_intercity','default_far')),
 amount numeric(10,2) not null check (amount>=0),
 estimated_time text not null,
 is_active boolean not null default true,
 updated_at timestamptz not null default now(),
 constraint delivery_fee_pair_required check (
  (fee_type='nearby_intercity' and origin_town is not null and destination_town is not null)
  or fee_type in ('collection','same_suburb','same_town','default_far')
 )
);
alter table public.products add column if not exists seller_town text;
alter table public.delivery_fees enable row level security;
drop policy if exists delivery_fees_public_read on public.delivery_fees;
create policy delivery_fees_public_read on public.delivery_fees for select to anon,authenticated using (is_active=true or private.is_admin());
drop policy if exists delivery_fees_admin_manage on public.delivery_fees;
create policy delivery_fees_admin_manage on public.delivery_fees for all to authenticated using (private.is_admin()) with check (private.is_admin());
grant select on public.delivery_fees to anon,authenticated;
grant insert,update,delete on public.delivery_fees to authenticated;

insert into public.delivery_fees(fee_code,origin_town,destination_town,fee_type,amount,estimated_time,is_active)
values
 ('collection',null,null,'collection',0,'Shop collection',true),
 ('same_suburb',null,null,'same_suburb',2,'Same day / next day',true),
 ('same_town',null,null,'same_town',3,'Same day / next day',true),
 ('default_far',null,null,'default_far',20,'2–4 days',true),
 ('harare_chitungwiza','Harare','Chitungwiza','nearby_intercity',5,'Same day / next day',true),
 ('harare_ruwa','Harare','Ruwa','nearby_intercity',5,'Same day / next day',true),
 ('harare_norton','Harare','Norton','nearby_intercity',5,'Same day / next day',true),
 ('harare_marondera','Harare','Marondera','nearby_intercity',5,'Same day / next day',true),
 ('harare_bindura','Harare','Bindura','nearby_intercity',5,'Same day / next day',true),
 ('harare_mazowe','Harare','Mazowe','nearby_intercity',5,'Same day / next day',true),
 ('harare_shamva','Harare','Shamva','nearby_intercity',5,'Same day / next day',true),
 ('harare_murewa','Harare','Murewa','nearby_intercity',5,'Same day / next day',true),
 ('harare_chegutu','Harare','Chegutu','nearby_intercity',5,'Same day / next day',true),
 ('chitungwiza_ruwa','Chitungwiza','Ruwa','nearby_intercity',5,'Same day / next day',true),
 ('chitungwiza_norton','Chitungwiza','Norton','nearby_intercity',5,'Same day / next day',true),
 ('ruwa_norton','Ruwa','Norton','nearby_intercity',5,'Same day / next day',true)
on conflict (fee_code) do update set origin_town=excluded.origin_town,destination_town=excluded.destination_town,
 fee_type=excluded.fee_type,amount=excluded.amount,estimated_time=excluded.estimated_time,is_active=true,updated_at=now();

create or replace function public.calculate_delivery_fee(
 p_seller_town text,p_seller_suburb text,p_buyer_town text,p_buyer_suburb text,p_collection boolean default false
) returns table(delivery_fee numeric,estimated_time text,fee_rule text)
language plpgsql stable security definer set search_path='' as $$
declare v_fee public.delivery_fees%rowtype; v_from text:=lower(trim(coalesce(p_seller_town,''))); v_to text:=lower(trim(coalesce(p_buyer_town,'')));
begin
 if p_collection then
  select * into v_fee from public.delivery_fees where fee_code='collection' and is_active;
 elsif v_from=v_to and v_from<>'' and lower(trim(coalesce(p_seller_suburb,'')))=lower(trim(coalesce(p_buyer_suburb,''))) and trim(coalesce(p_seller_suburb,''))<>'' then
  select * into v_fee from public.delivery_fees where fee_code='same_suburb' and is_active;
 elsif v_from=v_to and v_from<>'' then
  select * into v_fee from public.delivery_fees where fee_code='same_town' and is_active;
 else
  select * into v_fee from public.delivery_fees where is_active and fee_type='nearby_intercity'
   and ((lower(origin_town)=v_from and lower(destination_town)=v_to) or (lower(origin_town)=v_to and lower(destination_town)=v_from))
   order by id limit 1;
  if not found then select * into v_fee from public.delivery_fees where fee_code='default_far' and is_active; end if;
 end if;
 if not found then raise exception 'Delivery fee rule is not configured.'; end if;
 return query select v_fee.amount,v_fee.estimated_time,v_fee.fee_code;
end; $$;
revoke all on function public.calculate_delivery_fee(text,text,text,text,boolean) from public;
grant execute on function public.calculate_delivery_fee(text,text,text,text,boolean) to anon,authenticated;
