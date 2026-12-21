-- ChronoVault CV-09: integrity triggers.

-- RLS-independent existence check (invoker triggers must not be fooled by RLS).
create function public.cv_workspace_exists(ws uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$ select exists (select 1 from public.workspaces w where w.id = ws); $$;

-- Append-only enforcement: UPDATE/DELETE is blocked except for the service role.
-- Deletes cascading from a deleted workspace are allowed (workspace row is gone).
create function public.cv_block_mutation()
returns trigger
language plpgsql
as $$
begin
  if public.cv_is_service_role() then
    return coalesce(new, old);
  end if;
  if tg_op = 'DELETE'
     and not public.cv_workspace_exists(old.workspace_id) then
    return old; -- cascade from workspace deletion
  end if;
  raise exception '% on %.% is not allowed: rows are append-only', tg_op, tg_table_schema, tg_table_name
    using errcode = 'restrict_violation';
end;
$$;

create function public.cv_block_truncate()
returns trigger
language plpgsql
as $$
begin
  if public.cv_is_service_role() then
    return null;
  end if;
  raise exception 'TRUNCATE on %.% is not allowed', tg_table_schema, tg_table_name
    using errcode = 'restrict_violation';
end;
$$;

create trigger operations_append_only before update or delete on public.operations
  for each row execute function public.cv_block_mutation();
create trigger versions_append_only before update or delete on public.versions
  for each row execute function public.cv_block_mutation();
create trigger manifests_append_only before update or delete on public.snapshot_manifests
  for each row execute function public.cv_block_mutation();
create trigger operations_no_truncate before truncate on public.operations
  for each statement execute function public.cv_block_truncate();
create trigger versions_no_truncate before truncate on public.versions
  for each statement execute function public.cv_block_truncate();
create trigger manifests_no_truncate before truncate on public.snapshot_manifests
  for each statement execute function public.cv_block_truncate();

-- Versions: every parent must already exist in the same workspace (this also
-- makes the version graph acyclic by construction).
create function public.cv_check_version_parents()
returns trigger
language plpgsql
as $$
declare
  n int;
begin
  if cardinality(new.parent_ids) > 0 then
    select count(*) into n from public.versions v
      where v.workspace_id = new.workspace_id and v.id = any (new.parent_ids);
    -- duplicates are rejected by the table CHECK; compare against distinct parents
    if n <> (select count(distinct p) from unnest(new.parent_ids) p) then
      raise exception 'version % has a parent outside workspace % or missing', new.id, new.workspace_id
        using errcode = 'foreign_key_violation';
    end if;
  end if;
  return new;
end;
$$;
create trigger versions_check_parents before insert on public.versions
  for each row execute function public.cv_check_version_parents();

-- Branches: identity columns are immutable, head never moves to an older
-- version (never overwrite a newer version), branches cannot be deleted by
-- users (history is preserved).
create function public.cv_branch_guard()
returns trigger
language plpgsql
as $$
declare
  old_l bigint;
  new_l bigint;
begin
  if tg_op = 'DELETE' then
    if public.cv_is_service_role()
       or not public.cv_workspace_exists(old.workspace_id) then
      return old;
    end if;
    raise exception 'branches cannot be deleted' using errcode = 'restrict_violation';
  end if;
  if new.id <> old.id or new.workspace_id <> old.workspace_id
     or new.origin <> old.origin or new.created_at <> old.created_at
     or new.base_version_id is distinct from old.base_version_id then
    raise exception 'immutable branch column changed' using errcode = 'restrict_violation';
  end if;
  if new.head_version_id is distinct from old.head_version_id and old.head_version_id is not null then
    if new.head_version_id is null then
      raise exception 'branch head cannot be cleared' using errcode = 'restrict_violation';
    end if;
    select lamport into old_l from public.versions where id = old.head_version_id and workspace_id = old.workspace_id;
    select lamport into new_l from public.versions
      where id = new.head_version_id and workspace_id = old.workspace_id;
    if new_l is null then
      raise exception 'branch head must be a version of the same workspace' using errcode = 'foreign_key_violation';
    end if;
    if new_l < old_l then
      raise exception 'branch head cannot move to an older version' using errcode = 'restrict_violation';
    end if;
  end if;
  return new;
end;
$$;
create trigger branches_guard before update or delete on public.branches
  for each row execute function public.cv_branch_guard();

-- Workspace creator becomes owner automatically.
create function public.cv_workspace_creator_owner()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if new.created_by is not null then
    insert into public.workspace_members (workspace_id, user_id, role)
    values (new.id, new.created_by, 'owner')
    on conflict do nothing;
  end if;
  return new;
end;
$$;
create trigger workspaces_creator_owner after insert on public.workspaces
  for each row execute function public.cv_workspace_creator_owner();

-- A workspace must always keep at least one owner.
create function public.cv_keep_last_owner()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if old.role = 'owner'
     and (tg_op = 'DELETE' or new.role <> 'owner' or new.user_id <> old.user_id or new.workspace_id <> old.workspace_id)
     and exists (select 1 from public.workspaces w where w.id = old.workspace_id)
     and not exists (select 1 from public.workspace_members m
                     where m.workspace_id = old.workspace_id and m.role = 'owner' and m.user_id <> old.user_id) then
    raise exception 'workspace % must keep at least one owner', old.workspace_id
      using errcode = 'restrict_violation';
  end if;
  return coalesce(new, old);
end;
$$;
create trigger members_keep_last_owner before update or delete on public.workspace_members
  for each row execute function public.cv_keep_last_owner();

-- Profile row for every new auth user.
create function public.cv_handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  insert into public.profiles (id, display_name)
  values (new.id,
          left(coalesce(nullif(new.raw_user_meta_data ->> 'display_name', ''), split_part(coalesce(new.email, ''), '@', 1)), 100))
  on conflict do nothing;
  return new;
end;
$$;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.cv_handle_new_user();
