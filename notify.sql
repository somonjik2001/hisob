-- =====================================================================
-- Ҳисоб — паём ба Telegram ва/ё WhatsApp-и соҳиб (ройгон)
-- Ҳар вақте ки ШОГИРД харид, фурӯш, хароҷот, нест кардан, пӯшидани рӯз
-- ё сурати витрина сабт мекунад, ба WhatsApp-и шумо паём меояд.
-- Амалҳои худи соҳиб паём намефиристанд.
--
-- 1) Ин файлро пурра дар Supabase → SQL Editor → Run кунед.
-- 2) Баъд сатри охирро (дар поён) бо рақам ва калиди худ иҷро кунед.
-- =====================================================================

create extension if not exists pg_net;

-- Танзимот: рақам ва калид. Ҳеҷ кас аз барнома инро хонда наметавонад.
create table if not exists public.shop_notify (
  id      int primary key default 1 check (id = 1),
  phone   text,
  apikey  text,
  enabled boolean not null default true
);
alter table public.shop_notify alter column phone drop not null;
alter table public.shop_notify alter column apikey drop not null;
alter table public.shop_notify add column if not exists tg_token text;
alter table public.shop_notify add column if not exists tg_chat  text;
alter table public.shop_notify enable row level security;
revoke all on public.shop_notify from anon, authenticated;

create or replace function public.shop_money(n numeric) returns text
language sql immutable as $$
  select replace(to_char(coalesce(n, 0), 'FM999G999G999G990'), ',', ' ') || ' сом.'
$$;

create or replace function public.shop_wa(msg text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare c record;
begin
  select * into c from public.shop_notify where id = 1 and enabled;
  if not found then return; end if;
  if coalesce(c.tg_token, '') <> '' and coalesce(c.tg_chat, '') <> '' then
    perform net.http_post(
      url     := 'https://api.telegram.org/bot' || c.tg_token || '/sendMessage',
      body    := jsonb_build_object('chat_id', c.tg_chat, 'text', msg),
      headers := '{"Content-Type": "application/json"}'::jsonb
    );
  end if;
  if coalesce(c.phone, '') <> '' and coalesce(c.apikey, '') <> '' then
    perform net.http_get(
      url    := 'https://api.callmebot.com/whatsapp.php',
      params := jsonb_build_object('phone', c.phone, 'text', msg, 'apikey', c.apikey)
    );
  end if;
exception when others then
  null; -- паём нарафт — сабт бояд ҳамеша захира шавад
end $$;
revoke all on function public.shop_wa(text) from public, anon, authenticated;

create or replace function public.shop_wa_trg() returns trigger
language plpgsql security definer set search_path = public as $$
declare who text; m text;
begin
  if coalesce(public.shop_role(), '') = 'owner' then return null; end if;
  select coalesce(name, 'Фурӯшанда') into who from public.shop_staff where email = public.shop_email();
  who := coalesce(who, 'Фурӯшанда');

  if tg_table_name = 'shop_items' then
    if tg_op = 'INSERT' then
      m := '📥 Харид: ' || new.model || E'\n' || public.shop_money(new.buy_price);
    elsif new.deleted and not old.deleted then
      m := '🗑 Нест кард: ' || new.model || ' (' || public.shop_money(new.buy_price) || ')';
    elsif new.sold and not old.sold then
      m := '💰 Фурӯш: ' || new.model || E'\n' || public.shop_money(new.buy_price) || ' → ' || public.shop_money(new.sell_price)
        || E'\n' || case when new.sell_price >= new.buy_price then 'Фоида: +' else 'Зарар: −' end
        || public.shop_money(abs(new.sell_price - new.buy_price));
    elsif old.sold and not new.sold then
      m := '↩ Фурӯш бекор шуд: ' || new.model;
    elsif new.sold and new.sell_price is distinct from old.sell_price then
      m := '✏️ Нархи фурӯш иваз шуд: ' || new.model || E'\n' || public.shop_money(old.sell_price) || ' → ' || public.shop_money(new.sell_price);
    elsif new.buy_price is distinct from old.buy_price then
      m := '✏️ Нархи харид иваз шуд: ' || new.model || E'\n' || public.shop_money(old.buy_price) || ' → ' || public.shop_money(new.buy_price);
    end if;
  elsif tg_table_name = 'shop_cash' then
    if tg_op = 'INSERT' and new.kind = 'expense' then
      m := '💸 Хароҷот: ' || coalesce(new.note, '') || E'\n' || public.shop_money(new.amount);
    elsif tg_op = 'INSERT' then
      m := '💼 ' || case new.kind when 'to_owner' then 'Фоида гирифта шуд' when 'cash_in' then 'Сармоя' else 'Қарз баргашт' end
        || ': ' || public.shop_money(new.amount);
    elsif new.deleted and not old.deleted then
      m := '🗑 Нест кард: ' || coalesce(new.note, new.kind) || ' (' || public.shop_money(new.amount) || ')';
    end if;
  elsif tg_table_name = 'shop_days' and tg_op = 'INSERT' then
    -- рӯз пӯшида шуд → ҳисоботи пурра (shop_daily_report дар telegram.sql)
    begin
      perform public.shop_daily_report(new.day, coalesce(nullif(new.note, ''), ''));
    exception when others then
      m := '🧮 Рӯз пӯшида шуд (' || to_char(new.day, 'DD.MM') || E')\nДар қуттӣ шумурда шуд: ' || public.shop_money(new.cash_counted);
    end;
  elsif tg_table_name = 'shop_photos' and tg_op = 'INSERT' then
    m := '📷 Сурати витрина фиристода шуд';
  end if;

  if m is not null then perform public.shop_wa('Ҳисоб · ' || who || E'\n' || m); end if;
  return null;
end $$;

drop trigger if exists shop_items_wa on public.shop_items;
create trigger shop_items_wa after insert or update on public.shop_items
  for each row execute function public.shop_wa_trg();
drop trigger if exists shop_cash_wa on public.shop_cash;
create trigger shop_cash_wa after insert or update on public.shop_cash
  for each row execute function public.shop_wa_trg();
drop trigger if exists shop_days_wa on public.shop_days;
create trigger shop_days_wa after insert on public.shop_days
  for each row execute function public.shop_wa_trg();
drop trigger if exists shop_photos_wa on public.shop_photos;
create trigger shop_photos_wa after insert on public.shop_photos
  for each row execute function public.shop_wa_trg();

-- =====================================================================
-- TELEGRAM: токени ботро аз @BotFather гузоред (chat_id-ро Claude худ меёбад):
--   update public.shop_notify set tg_token = 'ТОКЕН';   -- агар сатр набошад:
--   insert into public.shop_notify (id, tg_token) values (1, 'ТОКЕН')
--     on conflict (id) do update set tg_token = excluded.tg_token, enabled = true;
--
-- WHATSAPP (CallMeBot):
--   insert into public.shop_notify (id, phone, apikey) values (1, '+44XXXXXXXXXX', 'КАЛИД')
--     on conflict (id) do update set phone = excluded.phone, apikey = excluded.apikey, enabled = true;
--
-- Санҷиш:      select public.shop_wa('Ҳисоб: санҷиш ✅');
-- Хомӯш:       update public.shop_notify set enabled = false;
-- =====================================================================
