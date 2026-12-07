-- =====================================================================
-- Ҳисоб — Telegram: тугмаҳои «Тасдиқ / Манъ» ва ҳисоботи шомгоҳ.
-- Талаб: notify.sql ва devices.sql пеш аз ин иҷро шуда бошанд.
-- =====================================================================
create extension if not exists pg_cron;

-- Паём ба Telegram, бо тугмаҳо (ихтиёрӣ)
create or replace function public.shop_tg(msg text, markup jsonb default null) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare c record; b jsonb;
begin
  select * into c from public.shop_notify where id = 1 and enabled;
  if not found or coalesce(c.tg_token, '') = '' or coalesce(c.tg_chat, '') = '' then return; end if;
  b := jsonb_build_object('chat_id', c.tg_chat, 'text', msg);
  if markup is not null then b := b || jsonb_build_object('reply_markup', markup); end if;
  perform net.http_post(url := 'https://api.telegram.org/bot' || c.tg_token || '/sendMessage',
                        body := b, headers := '{"Content-Type": "application/json"}'::jsonb);
exception when others then null;
end $$;
revoke all on function public.shop_tg(text, jsonb) from public, anon, authenticated;

create or replace function public.shop_tg_call(method text, body jsonb) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare t text;
begin
  select tg_token into t from public.shop_notify where id = 1;
  if coalesce(t, '') = '' then return; end if;
  perform net.http_post(url := 'https://api.telegram.org/bot' || t || '/' || method,
                        body := body, headers := '{"Content-Type": "application/json"}'::jsonb);
exception when others then null;
end $$;
revoke all on function public.shop_tg_call(text, jsonb) from public, anon, authenticated;

-- Телефони нав: паём бо тугмаҳо
create or replace function public.shop_device_check(p_label text) returns json
language plpgsql volatile security definer set search_path = public as $$
declare e text := public.shop_email(); h text := public.shop_device_hash(); st record; d record; s text; nid uuid;
begin
  select * into st from public.shop_staff where email = e;
  if not found then return json_build_object('status', 'nostaff'); end if;
  if h is null then return json_build_object('status', 'notoken'); end if;

  select * into d from public.shop_devices where token_hash = h;
  if found and d.email <> e then return json_build_object('status', 'blocked'); end if;
  if found then
    update public.shop_devices set last_seen = now() where id = d.id;
    s := d.status;
  else
    s := case when exists (select 1 from public.shop_devices where email = e) then 'pending' else 'approved' end;
    insert into public.shop_devices (email, token_hash, label, status, decided_at)
      values (e, h, left(coalesce(p_label, ''), 80), s, case when s = 'approved' then now() end)
      returning id into nid;
    if s = 'pending' then
      perform public.shop_tg(
        E'⚠️ Дастгоҳи нав\nКод: ' || st.name || E'\n' || coalesce(p_label, '') || E'\n\nАгар ин шумо ё шогирд набошед — «Манъ»-ро пахш кунед.',
        jsonb_build_object('inline_keyboard', jsonb_build_array(jsonb_build_array(
          jsonb_build_object('text', '✅ Тасдиқ', 'callback_data', 'ok:' || nid),
          jsonb_build_object('text', '⛔ Манъ',  'callback_data', 'no:' || nid)))));
    end if;
  end if;
  return json_build_object('status', s, 'role', st.role, 'name', st.name);
end $$;
revoke all on function public.shop_device_check(text) from public, anon;
grant execute on function public.shop_device_check(text) to authenticated;

-- Ҳолати хондани паёмҳои бот
create table if not exists public.shop_tg_state (
  id       int primary key default 1 check (id = 1),
  next_off bigint not null default 0,
  last_req bigint,
  req_at   timestamptz
);
alter table public.shop_tg_state enable row level security;
revoke all on public.shop_tg_state from anon, authenticated;
insert into public.shop_tg_state (id) values (1) on conflict do nothing;

-- Ҳар 15 сония: ҷавобҳои ботро мехонад (тугмаҳо, /report)
create or replace function public.shop_tg_poll() returns void
language plpgsql security definer set search_path = public, extensions as $$
declare n record; stt record; r record; u jsonb; cb jsonb; data text; act text; did uuid; dv record; txt text; maxid bigint;
begin
  select * into n from public.shop_notify where id = 1 and enabled;
  if not found or coalesce(n.tg_token, '') = '' or coalesce(n.tg_chat, '') = '' then return; end if;
  select * into stt from public.shop_tg_state where id = 1 for update;

  if stt.last_req is not null then
    select * into r from net._http_response where id = stt.last_req;
    if not found then
      if stt.req_at > now() - interval '60 seconds' then return; end if;  -- ҳанӯз ҷавоб наомад
    elsif r.status_code = 200 then
      maxid := stt.next_off - 1;
      for u in select * from jsonb_array_elements(coalesce(r.content::jsonb -> 'result', '[]')) loop
        maxid := greatest(maxid, (u ->> 'update_id')::bigint);
        cb := u -> 'callback_query';
        if cb is not null then
          if (cb -> 'from' ->> 'id') <> n.tg_chat then continue; end if;  -- танҳо соҳиб
          data := cb ->> 'data'; act := split_part(data, ':', 1);
          begin did := split_part(data, ':', 2)::uuid; exception when others then did := null; end;
          select * into dv from public.shop_devices where id = did;
          if found and act in ('ok', 'no') then
            update public.shop_devices set status = case act when 'ok' then 'approved' else 'blocked' end, decided_at = now() where id = did;
            txt := case act when 'ok' then '✅ Тасдиқ шуд: ' else '⛔ Манъ шуд: ' end || coalesce(dv.label, '') ||
                   case act when 'ok' then E'\nАкнун кодро дар он дастгоҳ боз ворид кунед.' else '' end;
          else
            txt := 'Ин дастгоҳ ёфт нашуд.';
          end if;
          perform public.shop_tg_call('answerCallbackQuery', jsonb_build_object('callback_query_id', cb ->> 'id', 'text', split_part(txt, E'\n', 1)));
          perform public.shop_tg_call('editMessageText', jsonb_build_object(
            'chat_id', n.tg_chat, 'message_id', (cb -> 'message' ->> 'message_id')::bigint, 'text', txt));
        elsif coalesce(u -> 'message' ->> 'text', '') like '/start s%'
              and public.shop_tg_seller_join(u -> 'message' -> 'chat' ->> 'id', u -> 'message' ->> 'text', u -> 'message' -> 'from' ->> 'first_name') then
          null;  -- шогирд пайваст шуд (seller_tg.sql)
        elsif (u -> 'message' -> 'chat' ->> 'id') = n.tg_chat then
          txt := lower(coalesce(u -> 'message' ->> 'text', ''));
          if txt like '/report%' or txt like '/hisob%' or txt in ('ҳисобот', 'хисобот', 'отчет', 'отчёт') then
            perform public.shop_daily_report();
          elsif txt like '/start%' then
            perform public.shop_tg(E'Ҳисоб 👋\nИн бот ба шумо харид, фурӯш ва ҳисоботи шомгоҳро мефиристад.\nҲисоботи ҳозира: /report');
          end if;
        end if;
      end loop;
      update public.shop_tg_state set next_off = maxid + 1 where id = 1;
    end if;
  end if;

  update public.shop_tg_state set
    last_req = net.http_get(url := 'https://api.telegram.org/bot' || n.tg_token || '/getUpdates',
                            params := jsonb_build_object('offset', (select next_off from public.shop_tg_state where id = 1)::text,
                                                         'allowed_updates', '["message","callback_query"]')),
    req_at = now()
  where id = 1;
end $$;
revoke all on function public.shop_tg_poll() from public, anon, authenticated;

-- Ҳисоботи рӯз
drop function if exists public.shop_daily_report(date);
create or replace function public.shop_daily_report(p_day date default null, p_note text default '', p_head text default '') returns void
language plpgsql security definer set search_path = public as $$
declare d date := coalesce(p_day, (now() at time zone 'Asia/Dushanbe')::date);
  nb int; sb numeric; ns int; rev numeric; prof numeric; loss numeric; exp numeric; toown numeric;
  cap numeric; kassa numeric; stock numeric; stockn int; profit_all numeric; dy record; ph int; old int; m text;
begin
  select count(*), coalesce(sum(buy_price), 0) into nb, sb from shop_items where not deleted and bought_day = d;
  select count(*), coalesce(sum(sell_price), 0),
         coalesce(sum(greatest(sell_price - buy_price, 0)), 0), coalesce(sum(greatest(buy_price - sell_price, 0)), 0)
    into ns, rev, prof, loss from shop_items where not deleted and sold and sold_day = d;
  select coalesce(sum(amount) filter (where kind = 'expense'), 0), coalesce(sum(amount) filter (where kind = 'to_owner'), 0)
    into exp, toown from shop_cash where not deleted and day = d;
  -- пул то охири рӯз (ҳамон формулаи барнома)
  select coalesce(sum(amount) filter (where kind = 'cash_in'), 0),
         coalesce(sum(amount) filter (where kind in ('expense', 'to_owner')), 0)
    into cap, profit_all from shop_cash where not deleted and day <= d;
  profit_all := -profit_all;
  select cap - coalesce(sum(buy_price) filter (where not (sold and sold_day <= d)), 0),
         coalesce(sum(buy_price) filter (where not (sold and sold_day <= d)), 0),
         count(*) filter (where not (sold and sold_day <= d)),
         profit_all + coalesce(sum(sell_price - buy_price) filter (where sold and sold_day <= d), 0),
         count(*) filter (where not (sold and sold_day <= d) and bought_day < d - 30)
    into kassa, stock, stockn, profit_all, old from shop_items where not deleted and bought_day <= d;
  select * into dy from shop_days where day = d;
  select count(*) into ph from shop_photos where day = d;

  m := p_head || '📊 Ҳисоботи ' || to_char(d, 'DD.MM.YYYY') || E'\n\n' ||
       '📥 Харид: ' || nb || ' дона · ' || shop_money(sb) || E'\n' ||
       '💰 Фурӯш: ' || ns || ' дона · ' || shop_money(rev) || E'\n' ||
       '📈 Фоида: +' || shop_money(prof) ||
       case when loss > 0 then E'\n📉 Зарар: −' || shop_money(loss) else '' end ||
       case when exp > 0 then E'\n💸 Хароҷот: −' || shop_money(exp) else '' end ||
       E'\n✅ Фоидаи соф: ' || shop_money(prof - loss - exp) ||
       case when toown > 0 then E'\n🏦 Фоида гирифта шуд: ' || shop_money(toown) else '' end ||
       E'\n\n💼 Касса: ' || shop_money(kassa) ||
       E'\n📦 Анбор: ' || stockn || ' дона · ' || shop_money(stock) ||
       E'\n💰 Фоидаи ҷамъшуда: ' || shop_money(profit_all) ||
       E'\n💵 Дар қуттӣ бояд бошад: ' || shop_money(kassa + profit_all) || E'\n\n' ||
       case when dy.day is null then '⚠️ Рӯз ҳанӯз пӯшида нашудааст'
            else '🧮 Рӯз пӯшида шуд · шумурда: ' || shop_money(dy.cash_counted) ||
                 case when abs(dy.cash_counted - (kassa + profit_all)) >= 1
                      then case when dy.cash_counted < kassa + profit_all then E'\n❗ Камбуд: ' else E'\n➕ Зиёдатӣ: ' end
                           || shop_money(abs(dy.cash_counted - (kassa + profit_all)))
                      else ' ✓' end end ||
       case when coalesce(p_note, '') <> '' then E'\n📝 ' || p_note else '' end ||
       E'\n' || case when ph > 0 then '📷 Сурати витрина ҳаст' else '📷 Сурати витрина нест' end ||
       case when old > 0 then E'\n⏳ ' || old || ' телефон зиёда аз 30 рӯз дар анбор' else '' end;
  perform public.shop_tg(m);
end $$;
revoke all on function public.shop_daily_report(date, text, text) from public, anon, authenticated;

-- Соати 23:00: агар рӯз пӯшида нашуда бошад — огоҳӣ ба соҳиб
create or replace function public.shop_late_check() returns void
language plpgsql security definer set search_path = public as $$
declare d date := (now() at time zone 'Asia/Dushanbe')::date;
begin
  if exists (select 1 from shop_days where day = d) then return; end if;  -- аллакай пӯшида, ҳисобот рафтааст
  perform public.shop_daily_report(d, '', E'⚠️ Соати 23:00 — рӯз ҳанӯз ПӮШИДА НАШУДААСТ!\nВақте шогирд рӯзро пӯшад, ҳисоботи пурра меояд.\n\n');
end $$;
revoke all on function public.shop_late_check() from public, anon, authenticated;

-- Ҷадвалҳо
-- Ҳисобот: вақте ки рӯз пӯшида мешавад (notify.sql). Соати 23:00 (Душанбе = 18:00 UTC) — огоҳӣ, агар пӯшида нашуда бошад.
select cron.unschedule(jobid) from cron.job where jobname in ('hisob-report', 'hisob-late', 'hisob-tg-poll');
select cron.schedule('hisob-late', '0 18 * * *', $$select public.shop_late_check()$$);
select cron.schedule('hisob-tg-poll', '15 seconds', $$select public.shop_tg_poll()$$);
