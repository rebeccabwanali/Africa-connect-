-- Zim Connect nationwide delivery fee rules.
-- Exact fee schedule supplied by the site owner:
-- $0 collection; $2 same suburb; $3 same town;
-- $5 Harare/Chitungwiza/Ruwa/Norton cluster;
-- $20 medium towns to/from that cluster; $30 all other nationwide towns.

delete from public.delivery_fees;
insert into public.delivery_fees(fee_code,origin_town,destination_town,fee_type,amount,estimated_time,is_active)
values
('collection',null,null,'collection',0,'Collection',true),
('same_suburb',null,null,'same_suburb',2,'Same Day',true),
('same_town',null,null,'same_town',3,'Same Day / Next Day',true),
('far_town_nationwide',null,null,'default_far',30,'2-4 Days',true),
('near_harare_chitungwiza','Harare','Chitungwiza','nearby_intercity',5,'Same Day / Next Day',true),
('near_harare_ruwa','Harare','Ruwa','nearby_intercity',5,'Same Day / Next Day',true),
('near_harare_norton','Harare','Norton','nearby_intercity',5,'Same Day / Next Day',true),
('near_chitungwiza_ruwa','Chitungwiza','Ruwa','nearby_intercity',5,'Same Day / Next Day',true),
('near_chitungwiza_norton','Chitungwiza','Norton','nearby_intercity',5,'Same Day / Next Day',true),
('near_ruwa_norton','Ruwa','Norton','nearby_intercity',5,'Same Day / Next Day',true),
('medium_harare_marondera','Harare','Marondera','nearby_intercity',20,'1-2 Days',true),
('medium_harare_bindura','Harare','Bindura','nearby_intercity',20,'1-2 Days',true),
('medium_harare_mazowe','Harare','Mazowe','nearby_intercity',20,'1-2 Days',true),
('medium_harare_shamva','Harare','Shamva','nearby_intercity',20,'1-2 Days',true),
('medium_harare_murehwa','Harare','Murehwa','nearby_intercity',20,'1-2 Days',true),
('medium_harare_chegutu','Harare','Chegutu','nearby_intercity',20,'1-2 Days',true),
('medium_chitungwiza_marondera','Chitungwiza','Marondera','nearby_intercity',20,'1-2 Days',true),
('medium_chitungwiza_bindura','Chitungwiza','Bindura','nearby_intercity',20,'1-2 Days',true),
('medium_chitungwiza_mazowe','Chitungwiza','Mazowe','nearby_intercity',20,'1-2 Days',true),
('medium_chitungwiza_shamva','Chitungwiza','Shamva','nearby_intercity',20,'1-2 Days',true),
('medium_chitungwiza_murehwa','Chitungwiza','Murehwa','nearby_intercity',20,'1-2 Days',true),
('medium_chitungwiza_chegutu','Chitungwiza','Chegutu','nearby_intercity',20,'1-2 Days',true),
('medium_ruwa_marondera','Ruwa','Marondera','nearby_intercity',20,'1-2 Days',true),
('medium_ruwa_bindura','Ruwa','Bindura','nearby_intercity',20,'1-2 Days',true),
('medium_ruwa_mazowe','Ruwa','Mazowe','nearby_intercity',20,'1-2 Days',true),
('medium_ruwa_shamva','Ruwa','Shamva','nearby_intercity',20,'1-2 Days',true),
('medium_ruwa_murehwa','Ruwa','Murehwa','nearby_intercity',20,'1-2 Days',true),
('medium_ruwa_chegutu','Ruwa','Chegutu','nearby_intercity',20,'1-2 Days',true),
('medium_norton_marondera','Norton','Marondera','nearby_intercity',20,'1-2 Days',true),
('medium_norton_bindura','Norton','Bindura','nearby_intercity',20,'1-2 Days',true),
('medium_norton_mazowe','Norton','Mazowe','nearby_intercity',20,'1-2 Days',true),
('medium_norton_shamva','Norton','Shamva','nearby_intercity',20,'1-2 Days',true),
('medium_norton_murehwa','Norton','Murehwa','nearby_intercity',20,'1-2 Days',true),
('medium_norton_chegutu','Norton','Chegutu','nearby_intercity',20,'1-2 Days',true);

create or replace function public.calculate_delivery_fee(
 p_seller_town text,p_seller_suburb text,p_buyer_town text,p_buyer_suburb text,p_collection boolean default false
)
returns table(delivery_fee numeric,estimated_time text,fee_rule text)
language plpgsql stable security definer set search_path=''
as $function$
declare
 v_from text:=lower(trim(coalesce(p_seller_town,'')));
 v_to text:=lower(trim(coalesce(p_buyer_town,'')));
 v_s_sub text:=lower(trim(coalesce(p_seller_suburb,'')));
 v_b_sub text:=lower(trim(coalesce(p_buyer_suburb,'')));
 v_fee numeric; v_days text; v_label text;
 v_nearby text[]:=array['harare','chitungwiza','ruwa','norton'];
 v_medium text[]:=array['marondera','bindura','mazowe','shamva','murehwa','chegutu'];
begin
 if coalesce(p_collection,false) then v_fee:=0;v_days:='Collection';v_label:='Collection from shop';
 elsif v_from=v_to and v_from<>'' and v_s_sub<>'' and v_s_sub=v_b_sub then v_fee:=2;v_days:='Same Day';v_label:='Same suburb';
 elsif v_from=v_to and v_from<>'' then v_fee:=3;v_days:='Same Day / Next Day';v_label:='Same town';
 elsif v_from=any(v_nearby) and v_to=any(v_nearby) then v_fee:=5;v_days:='Same Day / Next Day';v_label:='Harare nearby';
 elsif (v_from=any(v_nearby) and v_to=any(v_medium)) or (v_from=any(v_medium) and v_to=any(v_nearby)) then v_fee:=20;v_days:='1-2 Days';v_label:='Medium town';
 else v_fee:=30;v_days:='2-4 Days';v_label:='Far town nationwide';
 end if;
 return query select v_fee,v_days,v_label;
end;$function$;
grant execute on function public.calculate_delivery_fee(text,text,text,text,boolean) to anon,authenticated;
