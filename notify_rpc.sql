-- Соҳиб токени боти Telegram-ро аз Кабинет мегузорад (на аз SQL Editor)
create or replace function public.shop_set_tg(p_token text) returns json
language plpgsql volatile security definer set search_path = public as $$
begin
  if coalesce(public.shop_role(), '') <> 'owner' then raise exception 'Танҳо соҳиб'; end if;
  p_token := trim(coalesce(p_token, ''));
  if p_token !~ '^[0-9]+:[A-Za-z0-9_-]{20,}$' then raise exception 'Токен нодуруст аст'; end if;
  insert into public.shop_notify (id, tg_token, tg_chat, enabled) values (1, p_token, null, true)
    on conflict (id) do update set tg_token = excluded.tg_token, tg_chat = null, enabled = true;
  return json_build_object('ok', true);
end $$;
revoke all on function public.shop_set_tg(text) from public, anon;
grant execute on function public.shop_set_tg(text) to authenticated;

create or replace function public.shop_tg_status() returns json
language sql stable security definer set search_path = public as $$
  select case when coalesce(public.shop_role(), '') <> 'owner' then null else
    json_build_object('token', coalesce((select tg_token <> '' from public.shop_notify where id = 1), false),
                      'chat',  coalesce((select tg_chat  <> '' from public.shop_notify where id = 1), false)) end
$$;
revoke all on function public.shop_tg_status() from public, anon;
grant execute on function public.shop_tg_status() to authenticated;

-- Пайваст: ботро аз Telegram мепурсем, ки ба ӯ кӣ /start навишт
create or replace function public.shop_tg_link_start() returns bigint
language plpgsql volatile security definer set search_path = public, extensions as $$
declare t text;
begin
  if coalesce(public.shop_role(), '') <> 'owner' then raise exception 'Танҳо соҳиб'; end if;
  select tg_token into t from public.shop_notify where id = 1;
  if coalesce(t, '') = '' then raise exception 'Аввал токенро гузоред'; end if;
  return net.http_get(url := 'https://api.telegram.org/bot' || t || '/getUpdates');
end $$;
revoke all on function public.shop_tg_link_start() from public, anon;
grant execute on function public.shop_tg_link_start() to authenticated;

create or replace function public.shop_tg_link_finish(p_req bigint) returns text
language plpgsql volatile security definer set search_path = public, extensions as $$
declare r record; j jsonb; chat text; nm text;
begin
  if coalesce(public.shop_role(), '') <> 'owner' then raise exception 'Танҳо соҳиб'; end if;
  select * into r from net._http_response where id = p_req;
  if not found then return 'wait'; end if;
  if r.status_code = 401 or r.status_code = 404 then return 'badtoken'; end if;
  j := r.content::jsonb;
  select (u -> 'message' -> 'chat' ->> 'id'), coalesce(u -> 'message' -> 'chat' ->> 'first_name', '')
    into chat, nm
    from jsonb_array_elements(coalesce(j -> 'result', '[]'::jsonb)) u
    where u -> 'message' -> 'chat' ->> 'type' = 'private'
    order by (u ->> 'update_id')::bigint desc limit 1;
  if chat is null then return 'nostart'; end if;
  update public.shop_notify set tg_chat = chat, enabled = true where id = 1;
  perform public.shop_wa(E'Ҳисоб ✅\nTelegram пайваст шуд' || case when nm <> '' then ', ' || nm else '' end || E'!\nАкнун ҳар харид ва фурӯши фурӯшанда ба ин ҷо меояд.');
  return 'ok';
end $$;
revoke all on function public.shop_tg_link_finish(bigint) from public, anon;
grant execute on function public.shop_tg_link_finish(bigint) to authenticated;
