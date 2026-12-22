-- Only the creating account can retrieve its encrypted recovery envelope.
-- No shared reads, updates or replacement of an existing workspace secret.
create table public.account_workspace_keys (
  workspace_id uuid not null,
  user_id uuid not null,
  envelope text not null check (
    char_length(envelope) between 128 and 256 and envelope ~ '^CVW1\.[A-Za-z0-9_-]+=*$'
  ),
  primary key (workspace_id, user_id),
  foreign key (workspace_id, user_id)
    references public.workspace_members (workspace_id, user_id) on delete cascade
);
alter table public.account_workspace_keys enable row level security;
revoke all on public.account_workspace_keys from public, anon, authenticated;
grant select, insert on public.account_workspace_keys to authenticated;
create policy own_envelopes on public.account_workspace_keys for select to authenticated
  using (user_id = auth.uid());
create policy insert_own_envelope on public.account_workspace_keys for insert to authenticated
  with check (user_id = auth.uid() and public.is_workspace_member(workspace_id, 'owner'));

-- Serialize simultaneous first-device setups. A losing device must refresh
-- before linking its folder, never overwrite the winning device's secret.
create function public.create_account_workspace(member uuid, ws uuid, wrapped_key text)
returns void language plpgsql security invoker set search_path = public, pg_temp as $$
begin
  if member is distinct from auth.uid() or member is null then
    raise exception 'Sign in again to connect this folder.';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(member::text, 0));
  if exists (select 1 from public.workspace_members where user_id = member and role = 'owner') then
    raise exception 'Another device connected first. Try again to join its workspace.';
  end if;
  insert into public.workspaces (id, name, created_by) values (ws, 'My workspace', member);
  insert into public.account_workspace_keys (workspace_id, user_id, envelope)
    values (ws, member, wrapped_key);
end;
$$;
revoke all on function public.create_account_workspace(uuid, uuid, text) from public, anon;
grant execute on function public.create_account_workspace(uuid, uuid, text) to authenticated;
