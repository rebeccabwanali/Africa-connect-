-- Zim Connect order reference, retail/bulk snapshots, private receipts and status workflow.
-- Applied to Supabase project bjgevphfkukvcbtviwam. This file records the final schema/functions.

create sequence if not exists public.zc_order_reference_seq;
create or replace function public.next_zc_order_reference()
returns text language plpgsql volatile set search_path='' as $$
begin
 return 'ZC-'||to_char(now() at time zone 'UTC','YYYY')||'-'||lpad(nextval('public.zc_order_reference_seq'::regclass)::text,4,'0');
end; $$;

alter table public.products
 add column if not exists selling_type text not null default 'retail',
 add column if not exists retail_price numeric(12,2),
 add column if not exists bulk_price numeric(12,2),
 add column if not exists bulk_pack_size integer,
 add column if not exists minimum_order_quantity integer,
 add column if not exists seller_shop_name text,
 add column if not exists seller_suburb text,
 add column if not exists photos text[] not null default '{}';
alter table public.products drop constraint if exists products_selling_type_check;
alter table public.products add constraint products_selling_type_check check(selling_type in ('retail','bulk','both'));
alter table public.products drop constraint if exists products_bulk_values_check;
alter table public.products add constraint products_bulk_values_check check(
 selling_type='retail' or (bulk_price is not null and bulk_price>0 and bulk_pack_size>0 and minimum_order_quantity>0)
);
update public.products set retail_price=price where retail_price is null and selling_type='retail';

alter table public.orders
 add column if not exists reference_number text,
 add column if not exists buyer_town text,
 add column if not exists buyer_suburb text,
 add column if not exists buyer_whatsapp text,
 add column if not exists seller_shop_name text,
 add column if not exists seller_suburb text,
 add column if not exists rider_id uuid references auth.users(id),
 add column if not exists admin_confirmed_at timestamptz,
 add column if not exists delivery_fee_refunded_at timestamptz,
 add column if not exists product_price_due_on_delivery numeric(12,2) not null default 0,
 add column if not exists delivery_fee_paid_to_zim_connect_at timestamptz;
update public.orders set reference_number=coalesce(reference_number,case when order_number like 'ZC-%' then order_number else public.next_zc_order_reference() end);
alter table public.orders alter column reference_number set default public.next_zc_order_reference();
alter table public.orders alter column reference_number set not null;
create unique index if not exists orders_reference_number_uidx on public.orders(reference_number);
alter table public.orders drop constraint if exists orders_delivery_fee_status_check;
alter table public.orders add constraint orders_delivery_fee_status_check check(delivery_fee_status in ('pending','paid','released','refunded'));

alter table public.order_items
 add column if not exists product_title_snapshot text,
 add column if not exists product_photo_snapshot text,
 add column if not exists product_price_snapshot numeric(12,2),
 add column if not exists selling_type_snapshot text,
 add column if not exists bulk_pack_size integer,
 add column if not exists product_description_snapshot text,
 add column if not exists product_color_snapshot text,
 add column if not exists seller_shop_name_snapshot text,
 add column if not exists seller_suburb_snapshot text;
update public.order_items set
 product_title_snapshot=coalesce(product_title_snapshot,product_title),
 product_price_snapshot=coalesce(product_price_snapshot,unit_price),
 selling_type_snapshot=coalesce(selling_type_snapshot,'retail'),
 product_description_snapshot=coalesce(product_description_snapshot,product_description),
 product_color_snapshot=coalesce(product_color_snapshot,product_color);

alter table public.user_notifications
 add column if not exists reference_number text,
 add column if not exists image_url text;

create table if not exists public.order_events(
 id uuid primary key default gen_random_uuid(),
 order_id uuid not null references public.orders(id) on delete cascade,
 status text not null,
 actor_id uuid references auth.users(id),
 actor_label text not null default 'System',
 note text,
 created_at timestamptz not null default now()
);
create index if not exists order_events_order_created_idx on public.order_events(order_id,created_at);
alter table public.order_events enable row level security;
revoke all on public.order_events from anon,authenticated;
grant select on public.order_events to authenticated;
drop policy if exists "order participants read events" on public.order_events;
create policy "order participants read events" on public.order_events for select to authenticated using(
 exists(select 1 from public.orders o where o.id=order_events.order_id and
 (o.buyer_id=auth.uid() or (o.seller_id=auth.uid() and o.admin_confirmed_at is not null) or o.rider_id=auth.uid() or private.is_admin()))
);

-- Private addresses: buyers see their own orders, sellers only after admin confirmation,
-- riders only after assignment, and administrators see all.
drop policy if exists "sellers view their orders" on public.orders;
drop policy if exists "sellers view confirmed orders" on public.orders;
create policy "sellers view confirmed orders" on public.orders for select to authenticated
 using(seller_id=auth.uid() and admin_confirmed_at is not null);
drop policy if exists "riders view assigned orders" on public.orders;
create policy "riders view assigned orders" on public.orders for select to authenticated
 using(rider_id=auth.uid());

alter table public.profiles drop constraint if exists profiles_role_check;
alter table public.profiles add constraint profiles_role_check check(role in ('buyer','seller','provider','admin','rider'));

create or replace function private.fill_order_delivery_snapshot()
returns trigger language plpgsql set search_path='' as $$
begin
 if new.buyer_town is null then new.buyer_town:=new.delivery_city; end if;
 if new.buyer_suburb is null then new.buyer_suburb:=nullif(trim(split_part(coalesce(new.delivery_address,''),',',1)),''); end if;
 if new.buyer_whatsapp is null then new.buyer_whatsapp:=new.buyer_phone; end if;
 return new;
end; $$;
drop trigger if exists trg_fill_order_delivery_snapshot on public.orders;
create trigger trg_fill_order_delivery_snapshot before insert on public.orders
 for each row execute function private.fill_order_delivery_snapshot();

create or replace function public.place_order(
 p_product_ids uuid[],p_quantities integer[],p_buyer_name text,p_buyer_email text,p_buyer_phone text,
 p_delivery_address text,p_delivery_city text,p_delivery_country text,p_delivery_notes text default null,
 p_delivery_fee numeric default 0,p_payment_method text default 'cash_on_delivery'
) returns table(order_id uuid,order_number text,order_total numeric)
language plpgsql security definer set search_path='' as $$
declare
 v_buyer uuid:=auth.uid(); v_seller uuid; v_currency text; v_subtotal numeric(12,2); v_total numeric(12,2);
 v_order_id uuid; v_ref text; v_count integer; v_seller_name text; v_seller_suburb text;
begin
 if v_buyer is null then raise exception 'Please sign in to place an order.'; end if;
 if coalesce(array_length(p_product_ids,1),0)<1 or array_length(p_product_ids,1)>30 or array_length(p_product_ids,1)<>array_length(p_quantities,1) then raise exception 'Your cart is empty or invalid.'; end if;
 if exists(select 1 from unnest(p_quantities) q where q<1 or q>100) then raise exception 'Quantity must be between 1 and 100.'; end if;
 if coalesce(trim(p_buyer_name),'')='' or coalesce(trim(p_buyer_email),'')='' or coalesce(trim(p_buyer_phone),'')='' or coalesce(trim(p_delivery_address),'')='' or coalesce(trim(p_delivery_city),'')='' or coalesce(trim(p_delivery_country),'')='' then raise exception 'Please complete all required delivery and contact details.'; end if;
 if p_delivery_fee<0 or p_payment_method not in ('cash_on_delivery','manual_transfer') then raise exception 'Invalid delivery fee or payment method.'; end if;
 select count(*),min(p.seller_id::text)::uuid,min(p.currency),
 sum((case when p.selling_type='bulk' or (p.selling_type='both' and x.qty>=coalesce(p.minimum_order_quantity,2147483647)) then coalesce(p.bulk_price,p.price) else coalesce(p.retail_price,p.price) end)*x.qty),
 min(coalesce(p.seller_shop_name,p.seller_name)),min(p.seller_suburb)
 into v_count,v_seller,v_currency,v_subtotal,v_seller_name,v_seller_suburb
 from unnest(p_product_ids,p_quantities) x(pid,qty) join public.products p on p.id=x.pid
 where p.is_active=true
 and (private.is_admin() or (private.seller_access_active(p.seller_id) and exists(select 1 from public.profiles pr where pr.id=p.seller_id and pr.verification_status='approved' and pr.is_banned=false)))
 and (p.selling_type<>'bulk' or x.qty>=coalesce(p.minimum_order_quantity,1));
 if v_count<>array_length(p_product_ids,1) then raise exception 'Product unavailable, seller access expired, or bulk minimum order quantity not met.'; end if;
 if (select count(distinct p.seller_id) from unnest(p_product_ids) x(pid) join public.products p on p.id=x.pid where p.is_active=true)<>1 then raise exception 'Please checkout products from one seller at a time.'; end if;
 if (select count(distinct p.currency) from unnest(p_product_ids) x(pid) join public.products p on p.id=x.pid where p.is_active=true)<>1 then raise exception 'Please checkout products in the same currency.'; end if;
 v_total:=v_subtotal+p_delivery_fee;
 v_ref:=public.next_zc_order_reference();
 insert into public.orders(buyer_id,seller_id,buyer_name,buyer_email,buyer_phone,delivery_address,delivery_city,delivery_country,delivery_notes,subtotal,delivery_fee,total,currency,payment_method,reference_number,order_number,seller_shop_name,seller_suburb,product_price_due_on_delivery)
 values(v_buyer,v_seller,trim(p_buyer_name),trim(p_buyer_email),trim(p_buyer_phone),trim(p_delivery_address),trim(p_delivery_city),trim(p_delivery_country),nullif(trim(coalesce(p_delivery_notes,'')),''),v_subtotal,p_delivery_fee,v_total,v_currency,p_payment_method,v_ref,v_ref,v_seller_name,v_seller_suburb,v_subtotal)
 returning id into v_order_id;
 insert into public.order_items(order_id,buyer_id,seller_id,product_id,product_title,quantity,unit_price,currency,product_description,product_color,product_title_snapshot,product_photo_snapshot,product_price_snapshot,selling_type_snapshot,bulk_pack_size,product_description_snapshot,product_color_snapshot,seller_shop_name_snapshot,seller_suburb_snapshot)
 select v_order_id,v_buyer,p.seller_id,p.id,p.title,x.qty,
 (case when p.selling_type='bulk' or (p.selling_type='both' and x.qty>=coalesce(p.minimum_order_quantity,2147483647)) then coalesce(p.bulk_price,p.price) else coalesce(p.retail_price,p.price) end),
 p.currency,p.description,p.color,p.title,p.image_url,
 (case when p.selling_type='bulk' or (p.selling_type='both' and x.qty>=coalesce(p.minimum_order_quantity,2147483647)) then coalesce(p.bulk_price,p.price) else coalesce(p.retail_price,p.price) end),
 case when p.selling_type='bulk' or (p.selling_type='both' and x.qty>=coalesce(p.minimum_order_quantity,2147483647)) then 'bulk' else 'retail' end,
 p.bulk_pack_size,p.description,p.color,coalesce(p.seller_shop_name,p.seller_name),p.seller_suburb
 from unnest(p_product_ids,p_quantities) x(pid,qty) join public.products p on p.id=x.pid where p.is_active=true;
 return query select v_order_id,v_ref,v_total;
end; $$;
revoke all on function public.place_order(uuid[],integer[],text,text,text,text,text,text,text,numeric,text) from public,anon;
grant execute on function public.place_order(uuid[],integer[],text,text,text,text,text,text,text,numeric,text) to authenticated;

create or replace function public.admin_set_order_delivery_fee_status(p_order_id uuid,p_status text)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.orders%rowtype;
begin
 if not coalesce((select private.is_admin()),false) then raise exception 'Administrator access required.'; end if;
 if p_status not in ('pending','paid','refunded','released') then raise exception 'Invalid delivery fee status.'; end if;
 select * into v_order from public.orders where id=p_order_id for update;
 if not found then raise exception 'Order not found.'; end if;
 if p_status='paid' and v_order.delivery_quote_status<>'approved' then raise exception 'Buyer must approve the delivery quote before Zim Connect confirms payment.'; end if;
 update public.orders set delivery_fee_status=p_status,
  delivery_fee_paid_at=case when p_status='paid' then now() else delivery_fee_paid_at end,
  delivery_fee_paid_to_zim_connect_at=case when p_status='paid' then now() else delivery_fee_paid_to_zim_connect_at end,
  delivery_fee_refunded_at=case when p_status='refunded' then now() else delivery_fee_refunded_at end,
  delivery_fee_released_at=case when p_status='released' then now() else delivery_fee_released_at end,
  updated_at=now() where id=p_order_id;
end; $$;
revoke all on function public.admin_set_order_delivery_fee_status(uuid,text) from public,anon;
grant execute on function public.admin_set_order_delivery_fee_status(uuid,text) to authenticated;

create or replace function public.admin_confirm_order(p_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not coalesce((select private.is_admin()),false) then raise exception 'Administrator access required.'; end if;
 if not exists(select 1 from public.orders where id=p_order_id and delivery_fee_status='paid' and delivery_quote_status='approved') then raise exception 'Confirm the buyer-approved delivery fee is received by Zim Connect before confirming this order.'; end if;
 update public.orders set admin_confirmed_at=now(),order_status='accepted',updated_at=now() where id=p_order_id and admin_confirmed_at is null;
 if not found then raise exception 'Order not found or already confirmed.'; end if;
end; $$;
revoke all on function public.admin_confirm_order(uuid) from public,anon;
grant execute on function public.admin_confirm_order(uuid) to authenticated;

create or replace function public.admin_assign_order_rider(p_order_id uuid,p_rider_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not coalesce((select private.is_admin()),false) then raise exception 'Administrator access required.'; end if;
 if not exists(select 1 from public.profiles where id=p_rider_id and role='rider' and verification_status='approved' and is_verified=true and is_banned=false) then raise exception 'Choose an approved and verified rider account.'; end if;
 update public.orders set rider_id=p_rider_id,updated_at=now() where id=p_order_id and admin_confirmed_at is not null and delivery_fee_status='paid';
 if not found then raise exception 'Confirm the delivery fee is paid and the order is admin-confirmed before assigning a rider.'; end if;
 insert into public.order_events(order_id,status,actor_id,actor_label,note) values(p_order_id,'rider_assigned',auth.uid(),'Admin','Rider assigned');
end; $$;
revoke all on function public.admin_assign_order_rider(uuid,uuid) from public,anon;
grant execute on function public.admin_assign_order_rider(uuid,uuid) to authenticated;

create or replace function public.rider_update_order_status(p_order_id uuid,p_status text,p_note text default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.orders%rowtype;
begin
 if auth.uid() is null then raise exception 'Sign in required.'; end if;
 select * into v_order from public.orders where id=p_order_id and rider_id=auth.uid() for update;
 if not found then raise exception 'This order is not assigned to you.'; end if;
 if v_order.delivery_fee_status<>'paid' then raise exception 'Zim Connect must confirm the delivery fee before dispatch.'; end if;
 if p_status not in ('rider_collected','out_for_delivery','delivered') then raise exception 'Invalid rider status.'; end if;
 if p_status='rider_collected' then
  insert into public.order_events(order_id,status,actor_id,actor_label,note) values(p_order_id,'rider_collected',auth.uid(),'Rider',nullif(trim(coalesce(p_note,'')),''));
 elsif p_status='out_for_delivery' then
  update public.orders set order_status='shipped',updated_at=now() where id=p_order_id;
 elsif p_status='delivered' then
  update public.orders set order_status='delivered',delivered_at=now(),updated_at=now() where id=p_order_id;
 end if;
end; $$;
revoke all on function public.rider_update_order_status(uuid,text,text) from public,anon;
grant execute on function public.rider_update_order_status(uuid,text,text) to authenticated;

create or replace function public.confirm_order_received(p_order_id uuid,p_received boolean)
returns void language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null then raise exception 'Please sign in.'; end if;
 if not exists(select 1 from public.orders where id=p_order_id and buyer_id=auth.uid() and order_status='delivered') then raise exception 'Order is not ready for buyer confirmation.'; end if;
 if p_received then
  insert into public.order_events(order_id,status,actor_id,actor_label) values(p_order_id,'buyer_confirmed_received',auth.uid(),'Buyer');
  insert into public.order_events(order_id,status,actor_id,actor_label) values(p_order_id,'order_complete',auth.uid(),'System');
 else
  update public.orders set order_status='cancelled',updated_at=now() where id=p_order_id;
  insert into public.order_events(order_id,status,actor_id,actor_label,note) values(p_order_id,'dispute',auth.uid(),'Buyer','Buyer reported product not received or issue after delivery.');
 end if;
end; $$;
revoke all on function public.confirm_order_received(uuid,boolean) from public,anon;
grant execute on function public.confirm_order_received(uuid,boolean) to authenticated;

-- Status history and notifications are inserted by private triggers installed by the
-- corresponding Supabase migrations. They include reference_number and image_url.



create or replace function private.order_status_event()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_status text;
begin
 if tg_op='INSERT' then
  insert into public.order_events(order_id,status,actor_id,actor_label,note) values(new.id,'order_placed',new.buyer_id,'Buyer','Order created');
  insert into public.user_notifications(user_id,order_id,title,message,reference_number)
  select au.user_id,new.id,'Admin order alert · '||new.reference_number,new.reference_number||' New order placed. Review and confirm the order.',new.reference_number from public.admin_users au;
  return new;
 end if;
 if new.delivery_quote_status='quoted' and old.delivery_quote_status is distinct from new.delivery_quote_status then v_status:='delivery_fee_quoted'; end if;
 if new.delivery_fee_status='paid' and old.delivery_fee_status is distinct from new.delivery_fee_status then v_status:='delivery_fee_paid'; end if;
 if new.delivery_fee_status='refunded' and old.delivery_fee_status is distinct from new.delivery_fee_status then v_status:='delivery_fee_refunded'; end if;
 if new.admin_confirmed_at is not null and old.admin_confirmed_at is null then v_status:='admin_confirmed'; end if;
 if new.order_status is distinct from old.order_status and v_status is null then
  v_status:=case new.order_status when 'processing' then 'seller_preparing' when 'shipped' then 'out_for_delivery' when 'delivered' then 'delivered' else new.order_status end;
 end if;
 if v_status is not null then
  insert into public.order_events(order_id,status,actor_id,actor_label)
  values(new.id,v_status,auth.uid(),case when private.is_admin() then 'Admin' when auth.uid()=new.seller_id then 'Seller' when auth.uid()=new.rider_id then 'Rider' else 'System' end);
 end if;
 return new;
end; $$;
drop trigger if exists trg_orders_status_event on public.orders;
create trigger trg_orders_status_event after insert or update of order_status,delivery_quote_status,delivery_fee_status,admin_confirmed_at
 on public.orders for each row execute function private.order_status_event();

create or replace function private.order_event_notify()
returns trigger language plpgsql security definer set search_path='' as $$
declare
 v_ref text; v_title text; v_photo text; v_buyer_town text; v_buyer_suburb text; v_city text; v_country text;
 v_status text; v_buyer uuid; v_seller uuid; v_rider uuid; v_buyer_name text; v_buyer_phone text; v_address text;
 v_shop text; v_shop_suburb text; v_product_total numeric; v_currency text; v_selling_type text; v_qty integer; v_msg text;
begin
 select o.reference_number,o.buyer_town,o.buyer_suburb,o.delivery_city,o.delivery_country,o.buyer_id,o.seller_id,o.rider_id,o.buyer_name,o.buyer_phone,
        o.delivery_address,o.seller_shop_name,o.seller_suburb,o.subtotal,o.currency
 into v_ref,v_buyer_town,v_buyer_suburb,v_city,v_country,v_buyer,v_seller,v_rider,v_buyer_name,v_buyer_phone,
      v_address,v_shop,v_shop_suburb,v_product_total,v_currency
 from public.orders o where o.id=new.order_id;
 select oi.product_title_snapshot,oi.product_photo_snapshot,oi.selling_type_snapshot,oi.quantity
 into v_title,v_photo,v_selling_type,v_qty from public.order_items oi where oi.order_id=new.order_id order by oi.created_at limit 1;
 v_status:=new.status;
 v_msg:=v_ref||' '||replace(v_status,'_',' ')||'. Product: '||coalesce(v_title,'your order')||'.';
 if v_status='delivery_fee_quoted' then v_msg:=v_ref||' Delivery quotation is ready. Review and approve the delivery fee before dispatch.'; end if;
 if v_status='delivery_fee_paid' then v_msg:=v_ref||' Delivery fee confirmed by Zim Connect. Rider will collect your '||coalesce(v_title,'product')||' ('||coalesce(v_selling_type,'retail')||' x'||coalesce(v_qty,1)||'). Deliver to '||coalesce(v_buyer_suburb,v_buyer_town,v_city,'your address')||'.'; end if;
 if v_status='delivery_fee_refunded' then v_msg:=v_ref||' Delivery fee refunded by Zim Connect.'; end if;
 if v_status='delivered' then v_msg:=v_ref||' Did you receive this product? '||coalesce(v_title,'your product')||'. Open My Orders to confirm Yes or No and rate your experience.'; end if;
 if v_buyer is not null and v_status<>'order_placed' then
  insert into public.user_notifications(user_id,order_id,title,message,reference_number,image_url)
  values(v_buyer,new.order_id,'Order update · '||v_ref,v_msg,v_ref,v_photo);
 end if;
 if v_seller is not null and v_status<>'order_placed' and exists(select 1 from public.orders o where o.id=new.order_id and o.admin_confirmed_at is not null) then
  insert into public.user_notifications(user_id,order_id,title,message,reference_number,image_url)
  values(v_seller,new.order_id,'Seller order update · '||v_ref,
   case when v_status='delivery_fee_paid' then v_ref||' Delivery fee confirmed. Prepare '||coalesce(v_title,'product')||' ('||coalesce(v_selling_type,'retail')||' x'||coalesce(v_qty,1)||'). Buyer in '||coalesce(v_buyer_suburb,v_buyer_town,v_city,'Zimbabwe')||'. Rider coming to collect.'
   when v_status='admin_confirmed' then v_ref||' Order confirmed. Prepare '||coalesce(v_title,'product')||' ('||coalesce(v_selling_type,'retail')||' x'||coalesce(v_qty,1)||').'
   else v_msg end,v_ref,v_photo);
 end if;
 if v_rider is not null and v_status<>'order_placed' then
  insert into public.user_notifications(user_id,order_id,title,message,reference_number,image_url)
  values(v_rider,new.order_id,'Rider delivery · '||v_ref,
   case when v_status='rider_assigned' then v_ref||' Collect from '||coalesce(v_shop,'seller')||' · '||coalesce(v_shop_suburb,'pickup suburb not set')||', deliver to '||coalesce(v_buyer_name,'buyer')||' '||coalesce(v_buyer_suburb,v_buyer_town,v_city,'')||' ['||coalesce(v_address,'')||'], '||coalesce(v_country,'Zimbabwe')||'. Collect '||coalesce(v_currency,'USD')||' '||coalesce(v_product_total,0)::text||' product price on delivery.'
   else v_msg end,v_ref,v_photo);
 end if;
 if v_status in ('order_placed','delivery_fee_paid','delivery_fee_refunded','buyer_confirmed_received','dispute') then
  insert into public.user_notifications(user_id,order_id,title,message,reference_number,image_url)
  select au.user_id,new.order_id,'Admin alert · '||v_ref,v_msg,v_ref,v_photo from public.admin_users au;
 end if;
 return new;
end; $$;
drop trigger if exists trg_order_event_notify on public.order_events;
create trigger trg_order_event_notify after insert on public.order_events for each row execute function private.order_event_notify();

create or replace function private.notify_seller_order_item_snapshot()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_ref text;
begin
 select reference_number into v_ref from public.orders where id=new.order_id;
 insert into public.user_notifications(user_id,order_id,title,message,reference_number,image_url)
 values(new.seller_id,new.order_id,'New order · '||v_ref,
 v_ref||' New order. Prepare '||new.product_title_snapshot||' ('||new.selling_type_snapshot||' x'||new.quantity||'). Waiting for Zim Connect order confirmation.',
 v_ref,new.product_photo_snapshot);
 insert into public.user_notifications(user_id,order_id,title,message,reference_number,image_url)
 select o.buyer_id,new.order_id,'Order placed · '||v_ref,
 v_ref||' Your order was placed: '||new.product_title_snapshot||' ('||new.selling_type_snapshot||' x'||new.quantity||').',
 v_ref,new.product_photo_snapshot from public.orders o where o.id=new.order_id;
 insert into public.user_notifications(user_id,order_id,title,message,reference_number,image_url)
 select au.user_id,new.order_id,'New order · '||v_ref,
 v_ref||' New order record created. Confirm payment/delivery-fee checks before releasing to seller and assigning a rider.',
 v_ref,new.product_photo_snapshot from public.admin_users au;
 return new;
end; $$;
drop trigger if exists trg_notify_seller_order_item_snapshot on public.order_items;
create trigger trg_notify_seller_order_item_snapshot after insert on public.order_items
 for each row execute function private.notify_seller_order_item_snapshot();

create or replace function public.update_order_tracking(p_order_id uuid,p_status text,p_tracking_number text default null,p_courier_name text default null,p_estimated_delivery date default null,p_location text default null,p_note text default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.orders%rowtype;
begin
 if auth.uid() is null then raise exception 'Please sign in.'; end if;
 if p_status not in ('accepted','processing','shipped','delivered') then raise exception 'Invalid delivery status.'; end if;
 select * into v_order from public.orders where id=p_order_id for update;
 if not found or v_order.seller_id<>auth.uid() then raise exception 'Order not found.'; end if;
 if v_order.delivery_quote_status<>'approved' or v_order.delivery_fee_status<>'paid' then raise exception 'The buyer must approve the delivery charge and Zim Connect must confirm payment before dispatch.'; end if;
 if p_status in ('shipped','delivered') and coalesce(trim(p_tracking_number),'')='' then raise exception 'Enter a tracking number before marking this order shipped.'; end if;
 if p_status in ('shipped','delivered') and coalesce(trim(p_courier_name),'')='' then raise exception 'Enter the courier or delivery company.'; end if;
 update public.orders set order_status=p_status,tracking_number=nullif(trim(coalesce(p_tracking_number,'')),''),courier_name=nullif(trim(coalesce(p_courier_name,'')),''),estimated_delivery=p_estimated_delivery,
 shipped_at=case when p_status='shipped' then coalesce(shipped_at,now()) else shipped_at end,
 delivered_at=case when p_status='delivered' then coalesce(delivered_at,now()) else delivered_at end,updated_at=now()
 where id=p_order_id;
 insert into public.order_tracking_events(order_id,status,location,note,created_by)
 values(p_order_id,p_status,nullif(trim(coalesce(p_location,'')),''),nullif(trim(coalesce(p_note,'')),''),auth.uid());
end; $$;

revoke all on function private.fill_order_delivery_snapshot() from public,anon,authenticated;
revoke all on function private.order_status_event() from public,anon,authenticated;
revoke all on function private.order_event_notify() from public,anon,authenticated;
revoke all on function private.notify_seller_order_item_snapshot() from public,anon,authenticated;


-- Remove legacy triggers so each order step produces one detailed notification.
drop trigger if exists trg_notify_order_parties on public.orders;
drop trigger if exists trg_notify_seller_order_item on public.order_items;
revoke all on function public.notify_order_parties() from public,anon,authenticated;
revoke all on function private.notify_seller_order_item() from public,anon,authenticated;

-- Do not send an incomplete image-less order_placed event; the order-item snapshot
-- trigger sends the buyer, seller and admin the full reference and first-photo thumbnail.
create or replace function private.order_event_notify()
returns trigger language plpgsql security definer set search_path='' as $$
declare
 v_ref text; v_title text; v_photo text; v_buyer_town text; v_buyer_suburb text; v_city text; v_country text;
 v_status text; v_buyer uuid; v_seller uuid; v_rider uuid; v_buyer_name text; v_buyer_phone text; v_address text;
 v_shop text; v_shop_suburb text; v_product_total numeric; v_currency text; v_selling_type text; v_qty integer; v_msg text;
begin
 select o.reference_number,o.buyer_town,o.buyer_suburb,o.delivery_city,o.delivery_country,o.buyer_id,o.seller_id,o.rider_id,o.buyer_name,o.buyer_phone,
        o.delivery_address,o.seller_shop_name,o.seller_suburb,o.subtotal,o.currency
 into v_ref,v_buyer_town,v_buyer_suburb,v_city,v_country,v_buyer,v_seller,v_rider,v_buyer_name,v_buyer_phone,
      v_address,v_shop,v_shop_suburb,v_product_total,v_currency
 from public.orders o where o.id=new.order_id;
 select oi.product_title_snapshot,oi.product_photo_snapshot,oi.selling_type_snapshot,oi.quantity
 into v_title,v_photo,v_selling_type,v_qty from public.order_items oi where oi.order_id=new.order_id order by oi.created_at limit 1;
 v_status:=new.status;
 v_msg:=v_ref||' '||replace(v_status,'_',' ')||'. Product: '||coalesce(v_title,'your order')||'.';
 if v_status='delivery_fee_quoted' then v_msg:=v_ref||' Delivery quotation is ready. Review and approve the delivery fee before dispatch.'; end if;
 if v_status='delivery_fee_paid' then v_msg:=v_ref||' Delivery fee confirmed by Zim Connect. Rider will collect your '||coalesce(v_title,'product')||' ('||coalesce(v_selling_type,'retail')||' x'||coalesce(v_qty,1)||'). Deliver to '||coalesce(v_buyer_suburb,v_buyer_town,v_city,'your address')||'.'; end if;
 if v_status='delivery_fee_refunded' then v_msg:=v_ref||' Delivery fee refunded by Zim Connect.'; end if;
 if v_status='delivered' then v_msg:=v_ref||' Did you receive this product? '||coalesce(v_title,'your product')||'. Open My Orders to confirm Yes or No and rate your experience.'; end if;
 if v_buyer is not null and v_status<>'order_placed' then
  insert into public.user_notifications(user_id,order_id,title,message,reference_number,image_url)
  values(v_buyer,new.order_id,'Order update · '||v_ref,v_msg,v_ref,v_photo);
 end if;
 if v_seller is not null and v_status<>'order_placed' and exists(select 1 from public.orders o where o.id=new.order_id and o.admin_confirmed_at is not null) then
  insert into public.user_notifications(user_id,order_id,title,message,reference_number,image_url)
  values(v_seller,new.order_id,'Seller order update · '||v_ref,
   case when v_status='delivery_fee_paid' then v_ref||' Delivery fee confirmed. Prepare '||coalesce(v_title,'product')||' ('||coalesce(v_selling_type,'retail')||' x'||coalesce(v_qty,1)||'). Buyer in '||coalesce(v_buyer_suburb,v_buyer_town,v_city,'Zimbabwe')||'. Rider coming to collect.'
   when v_status='admin_confirmed' then v_ref||' Order confirmed. Prepare '||coalesce(v_title,'product')||' ('||coalesce(v_selling_type,'retail')||' x'||coalesce(v_qty,1)||').'
   else v_msg end,v_ref,v_photo);
 end if;
 if v_rider is not null and v_status<>'order_placed' then
  insert into public.user_notifications(user_id,order_id,title,message,reference_number,image_url)
  values(v_rider,new.order_id,'Rider delivery · '||v_ref,
   case when v_status='rider_assigned' then v_ref||' Collect from '||coalesce(v_shop,'seller')||' · '||coalesce(v_shop_suburb,'pickup suburb not set')||', deliver to '||coalesce(v_buyer_name,'buyer')||' '||coalesce(v_buyer_suburb,v_buyer_town,v_city,'')||' ['||coalesce(v_address,'')||'], '||coalesce(v_country,'Zimbabwe')||'. Collect '||coalesce(v_currency,'USD')||' '||coalesce(v_product_total,0)::text||' product price on delivery.'
   else v_msg end,v_ref,v_photo);
 end if;
 if v_status in ('delivery_fee_paid','delivery_fee_refunded','buyer_confirmed_received','dispute') then
  insert into public.user_notifications(user_id,order_id,title,message,reference_number,image_url)
  select au.user_id,new.order_id,'Admin alert · '||v_ref,v_msg,v_ref,v_photo from public.admin_users au;
 end if;
 return new;
end; $$;
