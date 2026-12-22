begin;
\ir _fixture.sql

select cvt.as_user(cvt.u(1));
select public.create_folder_workspace(cvt.u(1), cvt.u(301), ' minak ', 'CVW1.' || repeat('a', 180));
select cvt.assert_eq((select name from public.workspaces where id = cvt.u(301)), 'minak', 'second workspace named after folder');
select cvt.assert_eq((select envelope from public.account_workspace_keys where workspace_id = cvt.u(301)),
  'CVW1.' || repeat('a', 180), 'owner can fetch key on second device');
select cvt.expect_error($$select public.create_folder_workspace(cvt.u(1), cvt.u(302), 'bad', 'invalid')$$,
  '23514', 'reject invalid envelope');
select cvt.assert(not exists(select 1 from public.workspaces where id = cvt.u(302)), 'failed creation leaves no orphan workspace');
select cvt.expect_error($$select public.create_account_workspace(cvt.u(1), cvt.u(303), 'CVW1.' || repeat('a', 180))$$,
  'P0001', 'default bootstrap remains unique');
select cvt.as_user(cvt.u(2));
select cvt.expect_error($$select public.create_folder_workspace(cvt.u(1), cvt.u(304), 'wrong user', 'CVW1.' || repeat('a', 180))$$,
  '42501', 'cannot create for another user');
select cvt.assert(not exists(select 1 from public.account_workspace_keys where workspace_id = cvt.u(301)), 'keys remain private');
rollback;
