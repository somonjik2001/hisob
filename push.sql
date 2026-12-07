-- =====================================================================
-- Ҳисоб — паёмҳои худи барнома (push) ба телефони шогирд ва соҳиб.
-- Функсияи сервер: supabase/functions/hisob-push
-- =====================================================================
create table if not exists public.shop_push (
  id          uuid primary key default gen_random_uuid(),
  email       text not null,
  device_hash text,
  endpoint    text not null unique,
  sub         jsonb not null,
  created_at  timestamptz not null default now()
);
alter table public.shop_push enable row level security;
revoke all on public.shop_push from anon, authenticated;

alter table public.shop_notify add column if not exists push_secret text;

-- Телефон иҷозати паёмро дод → обунаро нигоҳ медорем
create or replace function public.shop_push_save(p_sub jsonb) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  if public.shop_role() is null then raise exception 'Иҷозат нест'; end if;
  if coalesce(p_sub ->> 'endpoint', '') !~ '^https://' then raise exception 'Обуна нодуруст'; end if;
  insert into public.shop_push (email, device_hash, endpoint, sub)
    values (public.shop_email(), public.shop_device_hash(), p_sub ->> 'endpoint', p_sub)
    on conflict (endpoint) do update set email = excluded.email, device_hash = excluded.device_hash, sub = excluded.sub;
end $$;
revoke all on function public.shop_push_save(jsonb) from public, anon;
grant execute on function public.shop_push_save(jsonb) to authenticated;

create or replace function public.shop_push_status() returns boolean
language sql stable security definer set search_path = public as $$
  select case when public.shop_role() is null then null
    else exists (select 1 from public.shop_push where email = public.shop_email() and device_hash = public.shop_device_hash()) end
$$;
revoke all on function public.shop_push_status() from public, anon;
grant execute on function public.shop_push_status() to authenticated;

-- Фиристодан: to = 'seller' | 'owner' | 'all'
create or replace function public.shop_push_send(p_to text, p_title text, p_body text, p_tag text default 'hisob') returns void
language plpgsql security definer set search_path = public, extensions as $$
declare s text;
begin
  select push_secret into s from public.shop_notify where id = 1;
  if coalesce(s, '') = '' then return; end if;
  perform net.http_post(
    url := 'https://gxvlmzypsfrdiyeptpfm.supabase.co/functions/v1/hisob-push',
    body := jsonb_build_object('secret', s, 'to', p_to, 'title', p_title, 'body', p_body, 'tag', p_tag),
    headers := '{"Content-Type": "application/json"}'::jsonb, timeout_milliseconds := 15000);
exception when others then null;
end $$;
revoke all on function public.shop_push_send(text, text, text, text) from public, anon, authenticated;

-- Хотиррасониҳо: акнун ҳам push, ҳам Telegram (агар шогирд пайваст бошад)
create or replace function public.shop_seller_remind(kind text) returns void
language plpgsql security definer set search_path = public as $$
declare d date := (now() at time zone 'Asia/Dushanbe')::date; ch text;
begin
  select tg_seller_chat into ch from public.shop_notify where id = 1 and enabled;
  if kind = 'photo' and not exists (select 1 from shop_photos where day = d) then
    perform public.shop_push_send('seller', '📷 Сурати витрина', 'Сурати витринаи имрӯз ҳанӯз гирифта нашудааст. Витрина → 📸 Сурат гирифтан', 'photo');
    perform public.shop_tg_to(ch, E'📷 Хотиррасонӣ: сурати витринаи имрӯз ҳанӯз гирифта нашудааст.\nБарнома → Витрина → 📸 Сурат гирифтан');
  elsif kind = 'close' and not exists (select 1 from shop_days where day = d) then
    perform public.shop_push_send('seller', '🧮 Рӯзро пӯшед', 'Пулро шумуред: Рӯз → Пӯшидани рӯз. Соати 23:00 ба соҳиб хабар меравад.', 'close');
    perform public.shop_tg_to(ch, E'🧮 Хотиррасонӣ: рӯзро пӯшед!\nПулро шумуред: Барнома → Рӯз → Пӯшидани рӯз.\nСоати 23:00 ба соҳиб хабар меравад.');
  end if;
end $$;
revoke all on function public.shop_seller_remind(text) from public, anon, authenticated;

-- 23:00: огоҳӣ ба соҳиб — Telegram + push
create or replace function public.shop_late_check() returns void
language plpgsql security definer set search_path = public as $$
declare d date := (now() at time zone 'Asia/Dushanbe')::date;
begin
  if exists (select 1 from shop_days where day = d) then return; end if;
  perform public.shop_daily_report(d, '', E'⚠️ Соати 23:00 — рӯз ҳанӯз ПӮШИДА НАШУДААСТ!\nВақте шогирд рӯзро пӯшад, ҳисоботи пурра меояд.\n\n');
  perform public.shop_push_send('owner', '⚠️ Рӯз пӯшида нашуд', 'Соати 23:00 — шогирд ҳанӯз рӯзро напӯшидааст.', 'late');
  perform public.shop_push_send('seller', '⚠️ Рӯз ҳанӯз пӯшида нашуд!', 'Ба соҳиб хабар рафт. Ҳозир рӯзро пӯшед: Рӯз → Пӯшидани рӯз.', 'close');
end $$;
revoke all on function public.shop_late_check() from public, anon, authenticated;
