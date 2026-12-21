-- ChronoVault demo seed. Runs after migrations (`supabase db reset`).
-- Operations 1 and 2 come from contracts/fixtures/operations.json; operation 3
-- is an extra edit. Demo login: demo@chronovault.test / demo-password
-- (password is only set when pgcrypto is available, as on Supabase).
begin;

do $$
declare
  pw text := null;
begin
  if to_regprocedure('extensions.crypt(text,text)') is not null then
    execute $q$select extensions.crypt('demo-password', extensions.gen_salt('bf'))$q$ into pw;
  end if;
  insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
                          raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
  values ('00000000-0000-0000-0000-000000000000', 'dede0000-0000-4000-8000-000000000001',
          'authenticated', 'authenticated', 'demo@chronovault.test', pw, now(),
          '{"provider":"email","providers":["email"]}', '{"display_name":"Demo User"}', now(), now())
  on conflict (id) do nothing;
end $$;

-- Device id matches the contract fixture.
insert into public.devices (id, user_id, name, platform, last_seen_at)
values ('a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d', 'dede0000-0000-4000-8000-000000000001',
        'Demo laptop', 'macos', '2026-12-21T10:01:00Z')
on conflict (id) do nothing;

-- Workspace (creator becomes owner via trigger).
insert into public.workspaces (id, name, description, created_by)
values ('5d2b8f0a-1c3e-4f6a-8b9d-0e1f2a3b4c5d', 'Demo workspace', 'Seed data for local development',
        'dede0000-0000-4000-8000-000000000001')
on conflict (id) do nothing;

insert into public.branches (id, workspace_id, name, origin, created_by, created_at)
values ('9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d', '5d2b8f0a-1c3e-4f6a-8b9d-0e1f2a3b4c5d', 'main', 'main',
        'dede0000-0000-4000-8000-000000000001', '2026-12-21T10:00:00Z')
on conflict (id) do nothing;

-- Versions (circular FKs are deferred until commit).
insert into public.versions (id, workspace_id, parent_ids, branch_id, operation_id, label, lamport, created_at) values
 ('7c1e9a2b-3d4f-4e5a-9b6c-7d8e9f0a1b2c', '5d2b8f0a-1c3e-4f6a-8b9d-0e1f2a3b4c5d', '{}',
  '9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d', '0b6f2c1e-4a43-4c1b-9d55-6f1d2a7e9b01', 'Create todo', 1, '2026-12-21T10:00:00.000Z'),
 ('8d2f0b3c-4e5a-4f6b-8c7d-8e9f0a1b2c3d', '5d2b8f0a-1c3e-4f6a-8b9d-0e1f2a3b4c5d', '{7c1e9a2b-3d4f-4e5a-9b6c-7d8e9f0a1b2c}',
  '9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d', '1c7a3d2f-5b54-4d2c-8e66-7a2e3b8f0c12', 'Rename todo to done', 2, '2026-12-21T10:00:05.250Z'),
 ('9e3a1c4d-5f6b-4a7c-9d8e-9f0a1b2c3d4e', '5d2b8f0a-1c3e-4f6a-8b9d-0e1f2a3b4c5d', '{8d2f0b3c-4e5a-4f6b-8c7d-8e9f0a1b2c3d}',
  '9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d', '2d8b4e3a-6c65-4e3d-8f77-8b3f4c9a1d23', 'Edit done', 3, '2026-12-21T10:00:10.500Z')
on conflict (id) do nothing;

insert into public.operations (id, workspace_id, device_id, kind, path, new_path, parent_version_id, version_id,
                               before_hash, after_hash, lamport, created_at, idempotency_key) values
 ('0b6f2c1e-4a43-4c1b-9d55-6f1d2a7e9b01', '5d2b8f0a-1c3e-4f6a-8b9d-0e1f2a3b4c5d', 'a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d',
  'create', 'notes/todo.md', null, null, '7c1e9a2b-3d4f-4e5a-9b6c-7d8e9f0a1b2c',
  null, 'sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
  1, '2026-12-21T10:00:00.000Z', 'a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d:1'),
 ('1c7a3d2f-5b54-4d2c-8e66-7a2e3b8f0c12', '5d2b8f0a-1c3e-4f6a-8b9d-0e1f2a3b4c5d', 'a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d',
  'rename', 'notes/todo.md', 'notes/done.md', '7c1e9a2b-3d4f-4e5a-9b6c-7d8e9f0a1b2c', '8d2f0b3c-4e5a-4f6b-8c7d-8e9f0a1b2c3d',
  'sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
  'sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
  2, '2026-12-21T10:00:05.250Z', 'a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d:2'),
 ('2d8b4e3a-6c65-4e3d-8f77-8b3f4c9a1d23', '5d2b8f0a-1c3e-4f6a-8b9d-0e1f2a3b4c5d', 'a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d',
  'edit', 'notes/done.md', null, '8d2f0b3c-4e5a-4f6b-8c7d-8e9f0a1b2c3d', '9e3a1c4d-5f6b-4a7c-9d8e-9f0a1b2c3d4e',
  'sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
  'sha256:2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824',
  3, '2026-12-21T10:00:10.500Z', 'a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d:3')
on conflict (id) do nothing;

update public.branches set head_version_id = '9e3a1c4d-5f6b-4a7c-9d8e-9f0a1b2c3d4e'
 where id = '9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d' and head_version_id is null;

insert into public.version_reviews (id, workspace_id, from_version_id, to_version_id, provider, model, prompt_version,
                                    status, summary, changes, risks, recommendation, created_by)
values ('3e9c5f4b-7d76-4f4e-9a88-9c4a5d0b2e34', '5d2b8f0a-1c3e-4f6a-8b9d-0e1f2a3b4c5d',
        '8d2f0b3c-4e5a-4f6b-8c7d-8e9f0a1b2c3d', '9e3a1c4d-5f6b-4a7c-9d8e-9f0a1b2c3d4e',
        'demo', 'demo-model-1', 'v1', 'completed',
        'The note content was replaced with a short greeting.',
        '[{"category":"content","description":"Replaced file body"}]',
        '[{"severity":"low","description":"Previous content is no longer in the head version"}]',
        'Keep both versions; compare manually.', 'dede0000-0000-4000-8000-000000000001')
on conflict (id) do nothing;

commit;
