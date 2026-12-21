-- ChronoVault CV-09: private `snapshots` bucket.
-- Object path convention: <workspace_id>/<content_hash>
--   content_hash is 'sha256:<64 hex>' (or bare 64 hex). Blobs are immutable and
--   content-addressed, so there is no UPDATE policy.

insert into storage.buckets (id, name, public)
values ('snapshots', 'snapshots', false)
on conflict (id) do update set public = false;

-- Returns the workspace uuid encoded in an object path, or null if the path
-- does not follow the convention (never raises).
create function public.cv_storage_workspace_id(object_name text)
returns uuid
language sql
immutable
as $$
  select case
    when object_name ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/(sha256:)?[0-9a-f]{64}$'
    then ((storage.foldername(object_name))[1])::uuid
  end;
$$;
grant execute on function public.cv_storage_workspace_id(text) to authenticated, service_role;

create policy "snapshots read by workspace members" on storage.objects
  for select to authenticated
  using (bucket_id = 'snapshots'
         and public.is_workspace_member(public.cv_storage_workspace_id(name)));

create policy "snapshots write by workspace editors" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'snapshots'
              and public.is_workspace_member(public.cv_storage_workspace_id(name), 'editor'));

create policy "snapshots delete by workspace owners" on storage.objects
  for delete to authenticated
  using (bucket_id = 'snapshots'
         and public.is_workspace_member(public.cv_storage_workspace_id(name), 'owner'));
