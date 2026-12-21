-- CV-10: pull_operations_by_seq, invite_member, workspace_member_list.
begin;
\ir _fixture.sql

create function pg_temp.op(n int, parent text default null, dev uuid default null, kind text default 'edit') returns jsonb
language sql as $$
  select jsonb_build_object(
    'id', cvt.u(1000 + n), 'workspace_id', cvt.u(100), 'device_id', coalesce(dev, cvt.u(11)),
    'kind', kind, 'path', 'notes/a.md', 'parent_version_id', parent,
    'version_id', cvt.u(2000 + n),
    'after_hash', 'sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    'lamport', n, 'created_at', '2026-12-21T10:00:0' || (n % 10) || '.250Z',
    'idempotency_key', coalesce(dev, cvt.u(11))::text || ':' || n) $$;
grant execute on function pg_temp.op(int,text,uuid,text) to authenticated;

-- Alice pushes lamports 5,6,7. Bob (offline earlier) then pushes lamport 1 on top.
select cvt.as_user(cvt.u(1));
select public.push_operations(jsonb_build_array(
  pg_temp.op(5, null, null, 'create'), pg_temp.op(6, cvt.u(2005)::text), pg_temp.op(7, cvt.u(2006)::text)));
select cvt.as_user(cvt.u(2));
select cvt.assert_eq((public.push_operations(jsonb_build_array(
  pg_temp.op(1, cvt.u(2007)::text, cvt.u(12))))->>'accepted')::int, 1, 'bob low-lamport op accepted');

-- A lamport cursor at 7 misses Bob's op; the seq cursor does not.
select cvt.assert_eq(jsonb_array_length(public.pull_operations(cvt.u(100), 7)->'operations'), 0, 'lamport cursor misses late low-lamport op');
create temp table s1 as select public.pull_operations_by_seq(cvt.u(100), 0, 2) as j;
grant select on s1 to authenticated;
select cvt.assert_eq((select jsonb_array_length(j->'operations') from s1), 2, 'page size honoured');
select cvt.assert_eq((select (j->>'has_more')::boolean from s1), true, 'has_more');
select cvt.assert_eq((select j->'operations'->0->>'id' from s1), cvt.u(1005)::text, 'insert order');
select cvt.assert((select (j->'operations'->0->>'server_seq')::bigint < (j->'operations'->1->>'server_seq')::bigint from s1), 'server_seq increases');
select cvt.assert((select j->'operations'->0 ? 'branch_id' from s1), 'branch_id included');
create temp table s2 as select public.pull_operations_by_seq(cvt.u(100), (select (j->>'next_since_seq')::bigint from s1), 2) as j;
grant select on s2 to authenticated;
select cvt.assert_eq((select jsonb_array_length(j->'operations') from s2), 2, 'second page');
select cvt.assert_eq((select j->'operations'->1->>'id' from s2), cvt.u(1001)::text, 'bob op found by seq');
select cvt.assert_eq((select (j->>'has_more')::boolean from s2), false, 'done');
select cvt.assert_eq((select (j->>'next_since_seq')::bigint from s2),
                     (select (j->'operations'->1->>'server_seq')::bigint from s2), 'next cursor = last seq');
select cvt.assert_eq((public.pull_operations_by_seq(cvt.u(100), 999999)->>'next_since_seq')::bigint, 999999::bigint, 'empty page keeps cursor');

-- RLS: outsider sees nothing.
select cvt.as_user(cvt.u(4));
select cvt.assert_eq(jsonb_array_length(public.pull_operations_by_seq(cvt.u(100))->'operations'), 0, 'outsider sees nothing');

-- server_seq is not writable by clients.
select cvt.as_admin();
select cvt.expect_error($$update public.operations set server_seq = 1 where id = cvt.u(1005)$$, null, 'server_seq immutable');

-- invite_member: owner only, existing users only.
select cvt.as_user(cvt.u(2));
select cvt.expect_error($$select public.invite_member(cvt.u(100), 'dave@example.test', 'editor')$$, '42501', 'editor cannot invite');
select cvt.as_user(cvt.u(1));
select cvt.expect_error($$select public.invite_member(cvt.u(100), 'nobody@example.test', 'editor')$$, 'P0002', 'unknown email');
select cvt.expect_error($$select public.invite_member(cvt.u(100), 'dave@example.test', 'admin')$$, '22023', 'bad role');
select cvt.assert_eq((public.invite_member(cvt.u(100), ' DAVE@example.test ', 'viewer')->>'added')::boolean, true, 'invite by email, case-insensitive');
select cvt.assert_eq((public.invite_member(cvt.u(100), 'dave@example.test', 'viewer')->>'added')::boolean, false, 're-invite is a no-op');
select cvt.as_user(cvt.u(4));
select cvt.assert_eq(jsonb_array_length(public.pull_operations_by_seq(cvt.u(100))->'operations'), 4, 'invited member can pull');

-- workspace_member_list: members only.
select cvt.assert_eq(jsonb_array_length(public.workspace_member_list(cvt.u(100))), 4, 'four members listed');
select cvt.assert_eq((select count(*) from jsonb_array_elements(public.workspace_member_list(cvt.u(100))) e where (e->>'is_me')::boolean), 1::bigint, 'is_me marks caller');
select cvt.as_user(cvt.u(3));
select cvt.expect_error($$select public.workspace_member_list(cvt.u(200))$$, '42501', 'non-member cannot list');

rollback;
