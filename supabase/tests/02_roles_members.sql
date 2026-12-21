-- Roles: viewer/editor/owner capabilities; members management; last-owner guard.
begin;
\ir _fixture.sql
select cvt.as_admin();
insert into public.branches (id, workspace_id, name, origin, created_by) values (cvt.u(300), cvt.u(100), 'main', 'main', cvt.u(1));

-- viewer carol: read ok, no writes
select cvt.as_user(cvt.u(3));
select cvt.assert_eq(cvt.count_of('select 1 from public.workspaces where id = cvt.u(100)'), 1::bigint, 'viewer reads workspace');
select cvt.assert_eq(cvt.count_of('select 1 from public.workspace_members where workspace_id = cvt.u(100)'), 3::bigint, 'viewer lists members');
select cvt.expect_error($$insert into public.branches (workspace_id, name, origin, created_by) values (cvt.u(100), 'b2', 'user', cvt.u(3))$$, '42501', 'viewer cannot insert branch');
select cvt.expect_error($$insert into public.operations (id, workspace_id, device_id, kind, path, version_id, lamport, created_at, idempotency_key)
   values (cvt.u(400), cvt.u(100), cvt.u(13), 'create', 'a.txt', cvt.u(500), 1, now(), cvt.u(13)::text || ':1')$$, '42501', 'viewer cannot insert op');
select cvt.expect_error($$insert into public.version_reviews (workspace_id, from_version_id, to_version_id, provider, model, prompt_version, created_by) values (cvt.u(100), cvt.u(1), cvt.u(2), 'p', 'm', 'v', cvt.u(3))$$, '42501', 'viewer cannot insert review');
select cvt.assert_eq(cvt.affected($$update public.workspaces set name = 'x' where id = cvt.u(100)$$), 0::bigint, 'viewer rename affects 0 rows');
select cvt.expect_error($$insert into public.workspace_members (workspace_id, user_id, role) values (cvt.u(100), cvt.u(3), 'owner')$$, '42501', 'viewer cannot promote self');

-- editor bob: can create branch, cannot manage members or delete workspace
select cvt.as_user(cvt.u(2));
select cvt.expect_ok($$insert into public.branches (id, workspace_id, name, origin, created_by) values (cvt.u(301), cvt.u(100), 'feature', 'user', cvt.u(2))$$);
select cvt.expect_error($$insert into public.branches (workspace_id, name, origin, created_by) values (cvt.u(100), 'spoof', 'user', cvt.u(1))$$, '42501', 'created_by must be caller');
select cvt.expect_error($$insert into public.workspace_members (workspace_id, user_id, role) values (cvt.u(100), cvt.u(4), 'viewer')$$, '42501', 'editor cannot add members');
select cvt.assert_eq(cvt.affected($$update public.workspace_members set role = 'owner' where workspace_id = cvt.u(100) and user_id = cvt.u(2)$$), 0::bigint, 'editor cannot self-promote');
select cvt.assert_eq(cvt.affected($$delete from public.workspaces where id = cvt.u(100)$$), 0::bigint, 'editor cannot delete workspace');
select cvt.expect_error($$delete from public.branches where id = cvt.u(301)$$, '42501', 'users cannot delete branches');
select cvt.expect_error($$update public.branches set origin = 'main' where id = cvt.u(301)$$, '42501', 'origin not updatable');

-- owner alice: manages members
select cvt.as_user(cvt.u(1));
select cvt.expect_ok($$insert into public.workspace_members (workspace_id, user_id, role) values (cvt.u(100), cvt.u(4), 'viewer')$$);
select cvt.expect_ok($$update public.workspace_members set role = 'editor' where workspace_id = cvt.u(100) and user_id = cvt.u(4)$$);
select cvt.assert_eq((select role from public.workspace_members where workspace_id = cvt.u(100) and user_id = cvt.u(4)), 'editor', 'role updated');
select cvt.expect_error($$insert into public.workspace_members (workspace_id, user_id, role) values (cvt.u(100), cvt.u(2), 'boss')$$, '23514', 'invalid role');
select cvt.expect_ok($$delete from public.workspace_members where workspace_id = cvt.u(100) and user_id = cvt.u(4)$$);
select cvt.expect_ok($$update public.workspaces set name = 'Renamed' where id = cvt.u(100)$$);

-- last owner guard
select cvt.as_admin(); update public.workspaces set created_at = created_at - interval '1 day'; select cvt.as_user(cvt.u(1));
select cvt.expect_error($$delete from public.workspace_members where workspace_id = cvt.u(100) and user_id = cvt.u(1)$$, '23001', 'last owner cannot leave');
select cvt.expect_error($$update public.workspace_members set role = 'editor' where workspace_id = cvt.u(100) and user_id = cvt.u(1)$$, '23001', 'last owner cannot demote');
-- after adding a second owner the first can leave
select cvt.expect_ok($$update public.workspace_members set role = 'owner' where workspace_id = cvt.u(100) and user_id = cvt.u(2)$$);
select cvt.expect_ok($$delete from public.workspace_members where workspace_id = cvt.u(100) and user_id = cvt.u(1)$$);
select cvt.assert_eq(cvt.count_of('select 1 from public.workspaces where id = cvt.u(100)'), 0::bigint, 'ex-member loses access');

-- bob (now sole owner) can delete the workspace
select cvt.as_user(cvt.u(2));
select cvt.expect_ok($$delete from public.workspaces where id = cvt.u(100)$$);
rollback;
