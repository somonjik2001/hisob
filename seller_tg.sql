-- =====================================================================
-- Ҳисоб — хотиррасонӣ ба Telegram-и ШОГИРД
--   19:00 — агар сурати витрина гирифта нашуда бошад
--   22:00 — агар рӯз пӯшида нашуда бошад
-- Фурӯшанда дар барнома тугмаи «✈️ Telegram» -ро пахш мекунад → бот кушода
-- мешавад → Start → пайваст. (Талаб: telegram.sql)
-- =====================================================================
alter table public.shop_notify
  add column if not exists tg_bot text,
  add column if not exists tg_seller_chat text,
  add column if not exists seller_code text,
  add column if not exists seller_code_at timestamptz;

create or replace function public.shop_tg_to(chat text, msg text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare t text;
begin
  select tg_token into t from public.shop_notify where id = 1 and enabled;
  if coalesce(t, '') = '' or coalesce(chat, '') = '' then return; end if;
  perform net.http_post(url := 'https://api.telegram.org/bot' || t || '/sendMessage',
    body := jsonb_build_object('chat_id', chat, 'text', msg), headers := '{"Content-Type": "application/json"}'::jsonb);
exception when others then null;
end $$;
revoke all on function public.shop_tg_to(text, text) from public, anon, authenticated;

-- Пайванди яккарата барои фурӯшанда (1 соат эътибор дорад)
create or replace function public.shop_tg_seller_link() returns json
language plpgsql volatile security definer set search_path = public as $$
declare c text; b text;
begin
  if public.shop_role() is null then raise exception 'Иҷозат нест'; end if;
  select tg_bot into b from public.shop_notify where id = 1;
  if coalesce(b, '') = '' then raise exception 'Соҳиб ҳанӯз Telegram-ро пайваст накардааст'; end if;
  c := 's' || substr(md5(random()::text || clock_timestamp()::text), 1, 20);
  update public.shop_notify set seller_code = c, seller_code_at = now() where id = 1;
  return json_build_object('url', 'https://t.me/' || b || '?start=' || c);
end $$;
revoke all on function public.shop_tg_seller_link() from public, anon;
grant execute on function public.shop_tg_seller_link() to authenticated;

create or replace function public.shop_tg_seller_status() returns boolean
language sql stable security definer set search_path = public as $$
  select case when public.shop_role() is null then null
              else coalesce((select tg_seller_chat <> '' from public.shop_notify where id = 1), false) end
$$;
revoke all on function public.shop_tg_seller_status() from public, anon;
grant execute on function public.shop_tg_seller_status() to authenticated;

-- Бот: «/start <код>» аз фурӯшанда
create or replace function public.shop_tg_seller_join(chat text, txt text, nm text) returns boolean
language plpgsql security definer set search_path = public as $$
declare n record;
begin
  select * into n from public.shop_notify where id = 1;
  if coalesce(n.seller_code, '') = '' or n.seller_code_at < now() - interval '1 hour' then return false; end if;
  if split_part(txt, ' ', 2) <> n.seller_code then return false; end if;
  update public.shop_notify set tg_seller_chat = chat, seller_code = null where id = 1;
  perform public.shop_tg_to(chat, E'Ҳисоб 👋\nTelegram пайваст шуд! Ман ба шумо хотиррасонӣ мефиристам:\n📷 19:00 — агар сурати витрина гирифта нашуда бошад\n🧮 22:00 — агар рӯз пӯшида нашуда бошад');
  perform public.shop_tg(E'✈️ Фурӯшанда Telegram-и худро пайваст кард' || case when coalesce(nm, '') <> '' then ' (' || nm || ')' else '' end || E'.\nАкнун хотиррасониҳо ба ӯ мераванд.');
  return true;
end $$;
revoke all on function public.shop_tg_seller_join(text, text, text) from public, anon, authenticated;

-- Хотиррасонӣ
create or replace function public.shop_seller_remind(kind text) returns void
language plpgsql security definer set search_path = public as $$
declare d date := (now() at time zone 'Asia/Dushanbe')::date; ch text;
begin
  select tg_seller_chat into ch from public.shop_notify where id = 1 and enabled;
  if coalesce(ch, '') = '' then return; end if;
  if kind = 'photo' and not exists (select 1 from shop_photos where day = d) then
    perform public.shop_tg_to(ch, E'📷 Хотиррасонӣ: сурати витринаи имрӯз ҳанӯз гирифта нашудааст.\nБарнома → Витрина → 📸 Сурат гирифтан');
  elsif kind = 'close' and not exists (select 1 from shop_days where day = d) then
    perform public.shop_tg_to(ch, E'🧮 Хотиррасонӣ: рӯзро пӯшед!\nПулро шумуред: Барнома → Рӯз → Пӯшидани рӯз.\nСоати 23:00 ба соҳиб хабар меравад.');
  end if;
end $$;
revoke all on function public.shop_seller_remind(text) from public, anon, authenticated;

-- 19:00 ва 22:00 Душанбе = 14:00 ва 17:00 UTC
select cron.unschedule(jobid) from cron.job where jobname in ('hisob-remind-photo', 'hisob-remind-close');
select cron.schedule('hisob-remind-photo', '0 14 * * *', $$select public.shop_seller_remind('photo')$$);
select cron.schedule('hisob-remind-close', '0 17 * * *', $$select public.shop_seller_remind('close')$$);
