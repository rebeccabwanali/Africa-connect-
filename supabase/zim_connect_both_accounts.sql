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