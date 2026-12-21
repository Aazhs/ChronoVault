-- ChronoVault CV-10: gap-free pull cursor and member invitations. Additive.
--
-- 1. operations.server_seq: a server-assigned, insert-ordered sequence. Pulling
--    by lamport can miss operations from a device that was offline for a long
--    time (its lamport values can be lower than another device's cursor).
--    server_seq always grows, and causal order is kept because an operation is
--    only pushed after its parents were pulled (so they already have a seq).
--    Concurrent transactions may commit seq values out of order, so clients
--    re-read a small overlap window; import is idempotent by operation id.
-- 2. pull_operations_by_seq(ws, since_seq, limit): pull by server_seq.
-- 3. invite_member(ws, email, role) / workspace_member_list(ws): owners add
--    existing users by email without exposing auth.users or other profiles.

alter table public.operations
  add column server_seq bigint generated always as identity;

create unique index operations_ws_server_seq_idx
  on public.operations (workspace_id, server_seq);

-- pull_operations_by_seq(ws, since_seq, limit)
--   -> {"operations":[Operation + branch_id + server_seq], "has_more":bool, "next_since_seq":n}
--   Operations with server_seq > since_seq ordered by server_seq, at most
--   `limit` (clamped to 1..1000). Continue from next_since_seq while has_more.
create function public.pull_operations_by_seq(ws uuid, since_seq bigint default 0, "limit" int default 500)
returns jsonb
language plpgsql
security invoker
stable
set search_path = public, pg_temp
as $$
declare
  lim int := least(greatest(coalesce("limit", 500), 1), 1000);
  rows jsonb;
  cnt int;
  last_s bigint;
begin
  select coalesce(jsonb_agg(public.cv_operation_json(o) || jsonb_build_object('server_seq', o.server_seq)
                            order by o.server_seq), '[]'::jsonb),
         count(*), max(o.server_seq)
    into rows, cnt, last_s
  from (
    select * from public.operations o
    where o.workspace_id = ws and o.server_seq > coalesce(since_seq, 0)
    order by o.server_seq
    limit lim + 1
  ) o;
  if cnt > lim then
    rows := rows - lim; -- drop the probe row
    last_s := (rows -> (lim - 1) ->> 'server_seq')::bigint;
    return jsonb_build_object('operations', rows, 'has_more', true, 'next_since_seq', last_s);
  end if;
  return jsonb_build_object('operations', rows, 'has_more', false,
                            'next_since_seq', coalesce(last_s, coalesce(since_seq, 0)));
end;
$$;

-- invite_member(ws, invitee_email, member_role) -> {"user_id": uuid, "role": text, "added": bool}
--   Owners only. The user must already have an account. Re-inviting an
--   existing member updates nothing and returns added=false.
create function public.invite_member(ws uuid, invitee_email text, member_role text default 'editor')
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  target uuid;
  inserted int;
begin
  if not public.is_workspace_member(ws, 'owner') then
    raise exception 'only workspace owners can invite members' using errcode = '42501';
  end if;
  if member_role not in ('owner', 'editor', 'viewer') then
    raise exception 'invalid role %', member_role using errcode = '22023';
  end if;
  select u.id into target from auth.users u where lower(u.email) = lower(trim(invitee_email)) limit 1;
  if target is null then
    raise exception 'no account with that email' using errcode = 'P0002';
  end if;
  insert into public.workspace_members (workspace_id, user_id, role)
  values (ws, target, member_role)
  on conflict (workspace_id, user_id) do nothing;
  get diagnostics inserted = row_count;
  return jsonb_build_object('user_id', target, 'role', member_role, 'added', inserted > 0);
end;
$$;

-- workspace_member_list(ws) -> [{"user_id","role","email","display_name","is_me"}]
--   Members only. Exposes co-members' email/display name for this workspace
--   and nothing else.
create function public.workspace_member_list(ws uuid)
returns jsonb
language plpgsql
security definer
stable
set search_path = public, pg_temp
as $$
begin
  if not public.is_workspace_member(ws, 'viewer') then
    raise exception 'not a member of this workspace' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'user_id', m.user_id,
             'role', m.role,
             'email', u.email,
             'display_name', p.display_name,
             'is_me', m.user_id = auth.uid())
           order by m.role, u.email)
    from public.workspace_members m
    join auth.users u on u.id = m.user_id
    left join public.profiles p on p.id = m.user_id
    where m.workspace_id = ws), '[]'::jsonb);
end;
$$;

revoke all on function public.pull_operations_by_seq(uuid, bigint, int) from public, anon;
revoke all on function public.invite_member(uuid, text, text) from public, anon;
revoke all on function public.workspace_member_list(uuid) from public, anon;
grant execute on function public.pull_operations_by_seq(uuid, bigint, int) to authenticated, service_role;
grant execute on function public.invite_member(uuid, text, text) to authenticated, service_role;
grant execute on function public.workspace_member_list(uuid) to authenticated, service_role;
