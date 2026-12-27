create or replace function public.shop_late_check() returns void
language plpgsql security definer set search_path = public as $$
declare d date := (now() at time zone 'Asia/Dushanbe')::date;
begin
  if exists (select 1 from shop_days where day = d) then return; end if;
  perform public.shop_daily_report(d, '', E'⚠️ Имрӯз рӯз пӯшида нашудааст.\n\n');
  perform public.shop_push_send('owner', '⚠️ Рӯз пӯшида нашуд', 'Имрӯз рӯз пӯшида нашудааст.', 'late');
  perform public.shop_push_send('seller', '⚠️ Рӯз ҳанӯз пӯшида нашуд!', 'Ҳозир рӯзро пӯшед: Рӯз → Пӯшидани рӯз.', 'close');
end $$;
revoke all on function public.shop_late_check() from public, anon, authenticated;

update public.shop_staff set name = 'Фурӯшанда' where name ilike 'шогирд';
