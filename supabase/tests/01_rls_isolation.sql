-- RLS isolation between users/workspaces, anon access, profiles, creator-owner.
begin;
\ir _fixture.sql

-- INSERT ... RETURNING works for the creator inside the creating transaction
select cvt.as_user(cvt.u(4));
with w as (insert into public.workspaces (name, created_by) values ('tmp', cvt.u(4)) returning id, name)
select cvt.assert_eq(name, 'tmp', 'insert returning visible') from w;
select cvt.as_admin();
delete from public.workspaces where name = 'tmp';
-- creator became owner automatically
select cvt.as_admin();
select cvt.assert_eq((select role from public.workspace_members where workspace_id = cvt.u(100) and user_id = cvt.u(1)), 'owner', 'creator is owner');
select cvt.assert_eq((select count(*) from public.profiles where id in (cvt.u(1), cvt.u(2), cvt.u(3), cvt.u(4))), 4::bigint, 'profiles auto-created');

-- alice sees only workspace A
select cvt.as_user(cvt.u(1));
select cvt.assert_eq(cvt.count_of('select 1 from public.workspaces'), 1::bigint, 'alice sees one workspace');
select cvt.assert_eq(cvt.count_of('select 1 from public.workspaces where id = cvt.u(200)'), 0::bigint, 'alice cannot see B');
select cvt.assert_eq(cvt.count_of('select 1 from public.workspace_members where workspace_id = cvt.u(200)'), 0::bigint, 'alice cannot see B members');
select cvt.assert_eq(cvt.count_of('select 1 from public.profiles'), 1::bigint, 'only own profile');

-- dave sees only B, and cannot write into A
select cvt.as_user(cvt.u(4));
select cvt.assert_eq(cvt.count_of('select 1 from public.workspaces'), 1::bigint, 'dave sees one workspace');
select cvt.expect_error($$insert into public.branches (workspace_id, name, origin) values (cvt.u(100), 'main', 'main')$$, '42501', 'outsider cannot create branch in A');
select cvt.expect_error($$insert into public.workspace_members (workspace_id, user_id, role) values (cvt.u(100), cvt.u(4), 'owner')$$, '42501', 'cannot self-join A');
select cvt.assert_eq(cvt.affected($$update public.workspaces set name = 'pwn' where id = cvt.u(100)$$), 0::bigint, 'outsider update affects 0 rows');
select cvt.assert_eq(cvt.affected($$delete from public.workspaces where id = cvt.u(100)$$), 0::bigint, 'outsider delete affects 0 rows');

-- cannot create a workspace on behalf of someone else
select cvt.as_user(cvt.u(4));
select cvt.expect_error($$insert into public.workspaces (name, created_by) values ('x', cvt.u(1))$$, '42501', 'created_by must be caller');
-- created_by cannot be edited
select cvt.as_user(cvt.u(4));
select cvt.expect_error($$update public.workspaces set created_by = cvt.u(1) where id = cvt.u(200)$$, '42501', 'created_by not updatable (column grants)');

-- anon sees nothing and cannot write
select cvt.as_anon();
select cvt.expect_error($$select * from public.workspaces$$, '42501', 'anon has no table privileges');
select cvt.expect_error($$select public.push_operations('[]')$$, '42501', 'anon cannot call push_operations');

-- profile: own only, own update only
select cvt.as_user(cvt.u(1));
select cvt.expect_ok($$update public.profiles set display_name = 'Alice' where id = cvt.u(1)$$);
select cvt.assert_eq(cvt.affected($$update public.profiles set display_name = 'x' where id = cvt.u(2)$$), 0::bigint, 'cannot update others profile');
select cvt.expect_error($$insert into public.profiles (id) values (cvt.u(1))$$, '42501', 'no direct profile insert');

-- workspace delete cascades history even though ops are append-only
select cvt.as_user(cvt.u(4));
select cvt.expect_ok($$delete from public.workspaces where id = cvt.u(200)$$);
select cvt.assert_eq(cvt.count_of('select 1 from public.workspaces'), 0::bigint, 'B deleted by its owner');
rollback;
