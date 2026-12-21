-- ChronoVault CV-09: row level security, grants and policies.

-- Membership helper. SECURITY DEFINER so policies on workspace_members itself
-- do not recurse. Roles are ordered viewer < editor < owner.
create function public.is_workspace_member(ws uuid, min_role text default 'viewer')
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1
    from public.workspace_members m
    where m.workspace_id = ws
      and m.user_id = auth.uid()
      and case m.role when 'owner' then 3 when 'editor' then 2 when 'viewer' then 1 else 0 end
          >= case min_role when 'owner' then 3 when 'editor' then 2 when 'viewer' then 1 else 99 end
  );
$$;

-- True if the device belongs to the caller (devices are user-scoped).
create function public.is_own_device(dev uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (select 1 from public.devices d where d.id = dev and d.user_id = auth.uid());
$$;

alter table public.profiles enable row level security;
alter table public.workspaces enable row level security;
alter table public.workspace_members enable row level security;
alter table public.devices enable row level security;
alter table public.branches enable row level security;
alter table public.snapshot_manifests enable row level security;
alter table public.versions enable row level security;
alter table public.operations enable row level security;
alter table public.version_reviews enable row level security;
alter table public.sync_cursors enable row level security;

-- Grants: start from nothing (Supabase default privileges grant everything).
revoke all on all tables in schema public from anon, authenticated;
revoke all on all functions in schema public from public, anon;
grant usage on schema public to anon, authenticated, service_role;
grant all on all tables in schema public to service_role;
grant all on all functions in schema public to service_role;

grant select on public.profiles to authenticated;
grant update (display_name, avatar_url) on public.profiles to authenticated;

grant select, insert, delete on public.workspaces to authenticated;
grant update (name, description) on public.workspaces to authenticated;
-- created_by is set by the client default (auth.uid()); RLS pins it.
grant select, insert, delete on public.workspace_members to authenticated;
grant update (role) on public.workspace_members to authenticated;
grant select, insert, delete on public.devices to authenticated;
grant update (name, platform, public_key, last_seen_at) on public.devices to authenticated;
grant select, insert on public.branches to authenticated;
grant update (name, head_version_id) on public.branches to authenticated;
grant select, insert on public.snapshot_manifests to authenticated;
grant select, insert on public.versions to authenticated;
grant select, insert on public.operations to authenticated;
grant select, insert, delete on public.version_reviews to authenticated;
grant update (status, summary, changes, risks, recommendation) on public.version_reviews to authenticated;
grant select, insert, delete on public.sync_cursors to authenticated;
grant update (last_pulled_lamport, last_pushed_lamport) on public.sync_cursors to authenticated;

grant execute on function public.is_workspace_member(uuid, text) to authenticated, service_role;
grant execute on function public.is_own_device(uuid) to authenticated, service_role;
grant execute on function public.cv_valid_path(text) to authenticated;
grant execute on function public.cv_valid_manifest_entries(jsonb) to authenticated;
grant execute on function public.cv_manifest_total_size(jsonb) to authenticated;
grant execute on function public.cv_is_service_role() to authenticated;
grant execute on function public.cv_workspace_exists(uuid) to authenticated;
grant execute on function public.cv_set_updated_at() to authenticated;

-- profiles: own row only.
create policy profiles_select_own on public.profiles for select to authenticated
  using (id = auth.uid());
create policy profiles_update_own on public.profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

-- workspaces
create policy workspaces_select on public.workspaces for select to authenticated
  using (public.is_workspace_member(id) or (created_by = auth.uid() and created_at = now()));
-- (second clause only matters inside the creating transaction: it lets
--  INSERT ... RETURNING see the new row before the owner-membership trigger
--  has run, without giving a removed creator any lasting access.)
create policy workspaces_insert on public.workspaces for insert to authenticated
  with check (created_by = auth.uid());
create policy workspaces_update on public.workspaces for update to authenticated
  using (public.is_workspace_member(id, 'owner'))
  with check (public.is_workspace_member(id, 'owner'));
create policy workspaces_delete on public.workspaces for delete to authenticated
  using (public.is_workspace_member(id, 'owner'));

-- workspace_members: members read; owners manage; anyone may leave.
create policy members_select on public.workspace_members for select to authenticated
  using (public.is_workspace_member(workspace_id));
create policy members_insert on public.workspace_members for insert to authenticated
  with check (public.is_workspace_member(workspace_id, 'owner'));
create policy members_update on public.workspace_members for update to authenticated
  using (public.is_workspace_member(workspace_id, 'owner'))
  with check (public.is_workspace_member(workspace_id, 'owner'));
create policy members_delete on public.workspace_members for delete to authenticated
  using (public.is_workspace_member(workspace_id, 'owner') or user_id = auth.uid());

-- devices: strictly own.
create policy devices_select on public.devices for select to authenticated
  using (user_id = auth.uid());
create policy devices_insert on public.devices for insert to authenticated
  with check (user_id = auth.uid());
create policy devices_update on public.devices for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy devices_delete on public.devices for delete to authenticated
  using (user_id = auth.uid());

-- branches (no DELETE policy: history is preserved)
create policy branches_select on public.branches for select to authenticated
  using (public.is_workspace_member(workspace_id));
create policy branches_insert on public.branches for insert to authenticated
  with check (public.is_workspace_member(workspace_id, 'editor') and created_by = auth.uid());
create policy branches_update on public.branches for update to authenticated
  using (public.is_workspace_member(workspace_id, 'editor'))
  with check (public.is_workspace_member(workspace_id, 'editor'));

-- snapshot_manifests (append-only)
create policy manifests_select on public.snapshot_manifests for select to authenticated
  using (public.is_workspace_member(workspace_id));
create policy manifests_insert on public.snapshot_manifests for insert to authenticated
  with check (public.is_workspace_member(workspace_id, 'editor') and created_by = auth.uid());

-- versions (append-only)
create policy versions_select on public.versions for select to authenticated
  using (public.is_workspace_member(workspace_id));
create policy versions_insert on public.versions for insert to authenticated
  with check (public.is_workspace_member(workspace_id, 'editor'));

-- operations (append-only); the device must belong to the caller.
create policy operations_select on public.operations for select to authenticated
  using (public.is_workspace_member(workspace_id));
create policy operations_insert on public.operations for insert to authenticated
  with check (public.is_workspace_member(workspace_id, 'editor') and public.is_own_device(device_id));

-- version_reviews: editors create; the creator or an owner may edit/delete.
create policy reviews_select on public.version_reviews for select to authenticated
  using (public.is_workspace_member(workspace_id));
create policy reviews_insert on public.version_reviews for insert to authenticated
  with check (public.is_workspace_member(workspace_id, 'editor') and created_by = auth.uid());
create policy reviews_update on public.version_reviews for update to authenticated
  using (public.is_workspace_member(workspace_id, 'editor')
         and (created_by = auth.uid() or public.is_workspace_member(workspace_id, 'owner')))
  with check (public.is_workspace_member(workspace_id, 'editor'));
create policy reviews_delete on public.version_reviews for delete to authenticated
  using (public.is_workspace_member(workspace_id, 'editor')
         and (created_by = auth.uid() or public.is_workspace_member(workspace_id, 'owner')));

-- sync_cursors: own device cursors, for workspaces the user belongs to.
create policy cursors_select on public.sync_cursors for select to authenticated
  using (user_id = auth.uid());
create policy cursors_insert on public.sync_cursors for insert to authenticated
  with check (user_id = auth.uid() and public.is_workspace_member(workspace_id));
create policy cursors_update on public.sync_cursors for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid() and public.is_workspace_member(workspace_id));
create policy cursors_delete on public.sync_cursors for delete to authenticated
  using (user_id = auth.uid());
