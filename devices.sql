-- =====================================================================
-- Ҳисоб — ҳимояи дастгоҳ: танҳо телефонҳои тасдиқшуда ворид мешаванд.
-- Ҳатто агар касе суроға ВА кодро донад, аз телефони дигар ҳеҷ чиз
-- намебинад, то соҳиб он телефонро дар кабинет тасдиқ накунад.
--
-- Қоида:
--   • Аввалин телефоне, ки бо коди ҳар кас ворид мешавад, худ тасдиқ мешавад.
--   • Ҳар телефони нав баъд аз он «интизор» мемонад; соҳиб дар
--     Кабинет → 📱 Дастгоҳҳо тасдиқ ё манъ мекунад.
--
-- Иҷро: Supabase → SQL Editor → ҳамаи ин файлро гузоред → Run.
-- (Баъд аз setup.sql. Такрор иҷро кардан бехатар аст.)
-- =====================================================================

create table if not exists public.shop_devices (
  id         uuid primary key default gen_random_uuid(),
  email      text not null,
  token_hash text not null unique,
  label      text,
  status     text not null default 'pending' check (status in ('approved','pending','blocked')),
  created_at timestamptz not null default now(),
  last_seen  timestamptz not null default now(),
  decided_at timestamptz
);
create index if not exists shop_devices_email_idx on public.shop_devices(email);

-- Калиди дастгоҳ аз сарлавҳаи x-hisob-device (худи калид нигоҳ дошта намешавад, танҳо hash)
create or replace function public.shop_device_hash() returns text
language sql stable as $$
  select case when coalesce(t, '') = '' then null
              else encode(sha256(convert_to(t, 'UTF8')), 'hex') end
  from (select nullif(current_setting('request.headers', true), '')::json ->> 'x-hisob-device' as t) h
$$;

-- Нақш бе санҷиши дастгоҳ (танҳо барои суратҳо ва дохили ин файл)
create or replace function public.shop_role_raw() returns text
language sql stable security definer set search_path = public as $$
  select role from public.shop_staff where email = public.shop_email()
$$;

-- Нақш ТАНҲО агар телефон тасдиқ шуда бошад. Ҳамаи қоидаҳои база инро истифода мебаранд.
create or replace function public.shop_role() returns text
language sql stable security definer set search_path = public as $$
  select s.role from public.shop_staff s
  where s.email = public.shop_email()
    and exists (select 1 from public.shop_devices d
                where d.email = s.email and d.status = 'approved'
                  and d.token_hash = public.shop_device_hash())
$$;

-- Барнома пас аз коди дуруст инро даъват мекунад
create or replace function public.shop_device_check(p_label text) returns json
language plpgsql volatile security definer set search_path = public as $$
declare e text := public.shop_email(); h text := public.shop_device_hash(); st record; d record; s text;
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
      values (e, h, left(coalesce(p_label, ''), 80), s, case when s = 'approved' then now() end);
    if s = 'pending' then
      begin
        execute 'select public.shop_wa($1)' using
          E'Ҳисоб ⚠️\nТелефони нав бо коди ' || st.name || E' кӯшиши даромадан кард:\n' || coalesce(p_label, '')
          || E'\nАгар ин шумо ё фурӯшанда набошед — тасдиқ накунед. Кабинет → 📱 Дастгоҳҳо';
      exception when others then null;
      end;
    end if;
  end if;
  return json_build_object('status', s, 'role', st.role, 'name', st.name);
end $$;
revoke all on function public.shop_device_check(text) from public, anon;
grant execute on function public.shop_device_check(text) to authenticated;

alter table public.shop_devices enable row level security;
revoke all on public.shop_devices from anon;
grant select, update, delete on public.shop_devices to authenticated;
drop policy if exists "devices owner read" on public.shop_devices;
drop policy if exists "devices owner update" on public.shop_devices;
drop policy if exists "devices owner delete" on public.shop_devices;
create policy "devices owner read" on public.shop_devices for select to authenticated
  using (public.shop_role() = 'owner');
create policy "devices owner update" on public.shop_devices for update to authenticated
  using (public.shop_role() = 'owner') with check (public.shop_role() = 'owner');
create policy "devices owner delete" on public.shop_devices for delete to authenticated
  using (public.shop_role() = 'owner');

-- Суратҳо: хидмати Storage сарлавҳаҳоро намегузаронад, барои ҳамин нақши бе дастгоҳ
drop policy if exists "hisob photos read"   on storage.objects;
drop policy if exists "hisob photos upload" on storage.objects;
drop policy if exists "hisob photos delete" on storage.objects;
create policy "hisob photos read" on storage.objects for select to authenticated
  using (bucket_id = 'hisob-photos' and public.shop_role_raw() is not null);
create policy "hisob photos upload" on storage.objects for insert to authenticated
  with check (bucket_id = 'hisob-photos' and public.shop_role_raw() is not null);
create policy "hisob photos delete" on storage.objects for delete to authenticated
  using (bucket_id = 'hisob-photos' and public.shop_role_raw() = 'owner');

-- =====================================================================
-- АГАР СОҲИБ ҲАМАИ ТЕЛЕФОНҲОИ ХУДРО ГУМ КУНАД — инро иҷро кунед;
-- баъд аввалин телефоне, ки бо коди соҳиб ворид шавад, тасдиқ мешавад:
--
-- delete from public.shop_devices where email = 'sohib.hisob@example.com';
-- =====================================================================
