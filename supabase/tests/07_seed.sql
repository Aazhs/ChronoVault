-- Seed data is present and consistent with the contract fixture.
begin;
select cvt.as_admin();
select cvt.assert_eq((select count(*) from public.operations where workspace_id = '5d2b8f0a-1c3e-4f6a-8b9d-0e1f2a3b4c5d'), 3::bigint, 'seed ops');
select cvt.assert_eq((select head_version_id from public.branches where origin = 'main' and workspace_id = '5d2b8f0a-1c3e-4f6a-8b9d-0e1f2a3b4c5d'), '9e3a1c4d-5f6b-4a7c-9d8e-9f0a1b2c3d4e'::uuid, 'seed head');
select cvt.assert_eq((select role from public.workspace_members where user_id = 'dede0000-0000-4000-8000-000000000001'), 'owner', 'demo owner');
-- contract fixture op #2 round-trips through pull_operations
select cvt.as_user('dede0000-0000-4000-8000-000000000001');
select cvt.assert_eq(
  (select o - 'branch_id' from jsonb_array_elements(public.pull_operations('5d2b8f0a-1c3e-4f6a-8b9d-0e1f2a3b4c5d', 1, 1)->'operations') o),
  '{"id":"1c7a3d2f-5b54-4d2c-8e66-7a2e3b8f0c12","workspace_id":"5d2b8f0a-1c3e-4f6a-8b9d-0e1f2a3b4c5d","device_id":"a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d","kind":"rename","path":"notes/todo.md","new_path":"notes/done.md","parent_version_id":"7c1e9a2b-3d4f-4e5a-9b6c-7d8e9f0a1b2c","version_id":"8d2f0b3c-4e5a-4f6b-8c7d-8e9f0a1b2c3d","before_hash":"sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad","after_hash":"sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad","lamport":2,"created_at":"2026-12-21T10:00:05.250Z","idempotency_key":"a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d:2"}'::jsonb,
  'fixture op 2 matches contract JSON');
rollback;
