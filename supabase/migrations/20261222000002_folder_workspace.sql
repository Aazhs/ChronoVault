-- Explicit folder creation can add more workspaces to an account. Keep the
-- single-default guard on create_account_workspace for simultaneous sign-ins.
create function public.create_folder_workspace(member uuid, ws uuid, folder_name text, wrapped_key text)
returns void language plpgsql security invoker set search_path = public, pg_temp as $$
begin
  if member is null or member is distinct from auth.uid() then
    raise exception 'Sign in again to create a workspace.' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(member::text, 0));
  insert into public.workspaces (id, name, created_by) values (ws, btrim(folder_name), member);
  insert into public.account_workspace_keys (workspace_id, user_id, envelope)
    values (ws, member, wrapped_key);
end;
$$;
revoke all on function public.create_folder_workspace(uuid, uuid, text, text) from public, anon;
grant execute on function public.create_folder_workspace(uuid, uuid, text, text) to authenticated;
