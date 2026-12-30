-- DOEY: إعدادات الغروبات
-- شغّل هذا الملف مرة واحدة من Supabase Dashboard > SQL Editor.

alter table public.chat_groups
  add column if not exists avatar_url text;

alter table public.chat_group_members
  add column if not exists nickname text;

-- السماح لكل عضو في الغروب بقراءة قائمة الأعضاء، وليس صاحب الغروب فقط.
drop policy if exists chat_group_members_select on public.chat_group_members;
create policy chat_group_members_select on public.chat_group_members
for select to authenticated using (
  exists (
    select 1 from public.chat_group_members mine
    where mine.group_id = chat_group_members.group_id
      and mine.user_id = auth.uid()
  )
);

create or replace function public.chat_group_members_info(p_group_id uuid)
returns table(user_id uuid, nickname text, display_name text, is_creator boolean)
language plpgsql stable security definer set search_path = public, auth as $$
begin
  if not exists (
    select 1 from public.chat_group_members m
    where m.group_id = p_group_id and m.user_id = auth.uid()
  ) then
    raise exception 'not a group member';
  end if;

  return query
  select m.user_id,
         m.nickname,
         coalesce(
           nullif(m.nickname, ''),
           nullif(u.raw_user_meta_data->>'full_name', ''),
           nullif(u.raw_user_meta_data->>'name', ''),
           split_part(coalesce(u.email, 'عضو'), '@', 1)
         ) as display_name,
         (g.created_by = m.user_id) as is_creator
  from public.chat_group_members m
  join public.chat_groups g on g.id = m.group_id
  left join auth.users u on u.id = m.user_id
  where m.group_id = p_group_id
  order by (g.created_by = m.user_id) desc, m.joined_at asc;
end $$;
grant execute on function public.chat_group_members_info(uuid) to authenticated;

create or replace function public.set_chat_group_nickname(p_group_id uuid, p_nickname text)
returns void language plpgsql security definer set search_path = public as $$
declare n text := btrim(coalesce(p_nickname, ''));
begin
  if char_length(n) not between 1 and 24 then raise exception 'bad nickname'; end if;
  update public.chat_group_members
     set nickname = n
   where group_id = p_group_id and user_id = auth.uid();
  if not found then raise exception 'not a group member'; end if;
end $$;
grant execute on function public.set_chat_group_nickname(uuid, text) to authenticated;

create or replace function public.update_chat_group(
  p_group_id uuid, p_name text, p_icon text default '💬', p_avatar_url text default null
) returns void language plpgsql security definer set search_path = public as $$
declare n text := btrim(coalesce(p_name, ''));
begin
  if char_length(n) not between 1 and 40 then raise exception 'bad group name'; end if;
  update public.chat_groups
     set name = n,
         icon = coalesce(nullif(btrim(p_icon), ''), '💬'),
         avatar_url = nullif(btrim(coalesce(p_avatar_url, '')), '')
   where id = p_group_id and created_by = auth.uid();
  if not found then raise exception 'only creator can update group'; end if;
end $$;
grant execute on function public.update_chat_group(uuid, text, text, text) to authenticated;

create or replace function public.leave_chat_group(p_group_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if exists (
    select 1 from public.chat_groups
    where id = p_group_id and created_by = auth.uid()
  ) then
    raise exception 'creator must delete group or transfer ownership';
  end if;
  delete from public.chat_group_members
   where group_id = p_group_id and user_id = auth.uid();
  if not found then raise exception 'not a group member'; end if;
end $$;
grant execute on function public.leave_chat_group(uuid) to authenticated;

create or replace function public.delete_chat_group(p_group_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not exists (
    select 1 from public.chat_groups
    where id = p_group_id and created_by = auth.uid()
  ) then
    raise exception 'only creator can delete group';
  end if;
  delete from public.chat_messages where room_key = 'grp:' || p_group_id::text;
  delete from public.chat_groups where id = p_group_id;
end $$;
grant execute on function public.delete_chat_group(uuid) to authenticated;

-- Realtime/member count is fetched from chat_group_members through the secure RPC above.
