-- push_operations / pull_operations semantics.
begin;
\ir _fixture.sql

create function pg_temp.op(n int, parent text default null, dev uuid default null, ws uuid default null, kind text default 'edit', extra jsonb default '{}') returns jsonb
language sql as $$
  select jsonb_build_object(
    'id', cvt.u(1000 + n), 'workspace_id', coalesce(ws, cvt.u(100)), 'device_id', coalesce(dev, cvt.u(11)),
    'kind', kind, 'path', 'notes/a.md', 'parent_version_id', parent,
    'version_id', cvt.u(2000 + n),
    'after_hash', 'sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    'lamport', n, 'created_at', '2026-12-21T10:00:0' || n || '.250Z',
    'idempotency_key', coalesce(dev, cvt.u(11))::text || ':' || n) || extra $$;
grant execute on function pg_temp.op(int,text,uuid,uuid,text,jsonb) to authenticated;

select cvt.as_user(cvt.u(1));
-- batch given out of lamport order; parents resolved by processing order
create temp table r1 as select public.push_operations(jsonb_build_array(
  pg_temp.op(2, cvt.u(2001)::text), pg_temp.op(1, null, null, null, 'create'), pg_temp.op(3, cvt.u(2002)::text))) as j;
grant select on r1 to authenticated;
select cvt.assert_eq((select (j->>'accepted')::int from r1), 3, 'three accepted');
select cvt.assert_eq((select j->'results'->0->>'status' from r1), 'accepted', 'result order follows input order');
select cvt.assert_eq((select j->'results'->0->>'idempotency_key' from r1), cvt.u(11)::text || ':2', 'result 0 is input 0');

-- main branch auto-created, head fast-forwarded to latest version
select cvt.assert_eq((select head_version_id from public.branches where workspace_id = cvt.u(100) and origin = 'main'), cvt.u(2003), 'main head advanced');
select cvt.assert_eq((select count(*) from public.versions where workspace_id = cvt.u(100)), 3::bigint, 'versions materialized');
select cvt.assert_eq((select parent_ids from public.versions where id = cvt.u(2002)), array[cvt.u(2001)], 'version parent link');

-- idempotency: re-push same ops => duplicate; new op alongside => accepted
create temp table r2 as select public.push_operations(jsonb_build_array(pg_temp.op(1, null, null, null, 'create'), pg_temp.op(3, cvt.u(2002)::text), pg_temp.op(4, cvt.u(2003)::text))) as j;
grant select on r2 to authenticated;
select cvt.assert_eq((select j->'results'->0->>'status' from r2), 'duplicate', 'duplicate #1');
select cvt.assert_eq((select j->'results'->1->>'status' from r2), 'duplicate', 'duplicate #3');
select cvt.assert_eq((select j->'results'->2->>'status' from r2), 'accepted', 'new op accepted');
select cvt.assert_eq((select (j->>'duplicate')::int from r2), 2, 'duplicate counter');
select cvt.assert_eq((select count(*) from public.operations where workspace_id = cvt.u(100)), 4::bigint, 'no double insert');

-- same idempotency key, different id => rejected already_exists
select cvt.assert_eq((public.push_operations(jsonb_build_array(pg_temp.op(4, cvt.u(2003)::text, null, null, 'edit', jsonb_build_object('id', cvt.u(9999)))))->'results'->0->'error'->>'code'), 'already_exists', 'key reuse with other id');

-- rejected: broken parent (missing), bad path, bad hash, bad uuid, non-object, lamport 0
create temp table r3 as select public.push_operations(jsonb_build_array(
  pg_temp.op(10, cvt.u(7777)::text),
  pg_temp.op(11, cvt.u(2004)::text, null, null, 'edit', '{"path":"../x"}'),
  pg_temp.op(12, cvt.u(2004)::text, null, null, 'edit', '{"after_hash":"nope"}'),
  pg_temp.op(13, cvt.u(2004)::text, null, null, 'edit', '{"id":"NOT-A-UUID"}'),
  '"scalar"'::jsonb,
  pg_temp.op(14, cvt.u(2004)::text, null, null, 'edit', '{"lamport":0}'),
  pg_temp.op(15, cvt.u(2004)::text, null, null, 'edit'))) as j;
grant select on r3 to authenticated;
select cvt.assert_eq((select j->'results'->0->>'status' from r3), 'rejected', 'missing parent rejected');
select cvt.assert_eq((select j->'results'->0->'error'->>'code' from r3), 'integrity_failure', 'missing parent code');
select cvt.assert_eq((select j->'results'->1->'error'->>'code' from r3), 'invalid_argument', 'bad path code');
select cvt.assert_eq((select j->'results'->2->'error'->>'code' from r3), 'invalid_argument', 'bad hash code');
select cvt.assert_eq((select j->'results'->3->>'status' from r3), 'rejected', 'bad uuid rejected');
select cvt.assert_eq((select j->'results'->4->>'status' from r3), 'rejected', 'non-object rejected');
select cvt.assert_eq((select j->'results'->5->>'status' from r3), 'rejected', 'lamport 0 rejected');
select cvt.assert_eq((select j->'results'->6->>'status' from r3), 'accepted', 'valid op in same batch still accepted');
select cvt.assert_eq((select (j->>'rejected')::int from r3), 6, 'rejected counter');
-- rejected ops left nothing behind (no orphan versions)
select cvt.assert_eq((select count(*) from public.versions where id in (cvt.u(2010), cvt.u(2011), cvt.u(2012), cvt.u(2014))), 0::bigint, 'no orphan versions');

-- permissions: viewer, outsider, foreign device
select cvt.as_user(cvt.u(3));
select cvt.assert_eq((public.push_operations(jsonb_build_array(pg_temp.op(20, cvt.u(2015)::text, cvt.u(13))))->'results'->0->>'status'), 'rejected', 'viewer rejected');
select cvt.as_user(cvt.u(4));
select cvt.assert_eq((public.push_operations(jsonb_build_array(pg_temp.op(20, cvt.u(2015)::text, cvt.u(14))))->'results'->0->>'status'), 'rejected', 'outsider rejected');
select cvt.as_user(cvt.u(2));
select cvt.assert_eq((public.push_operations(jsonb_build_array(pg_temp.op(20, cvt.u(2015)::text, cvt.u(11))))->'results'->0->>'status'), 'rejected', 'editor using alice device rejected');
select cvt.assert_eq((public.push_operations(jsonb_build_array(pg_temp.op(21, cvt.u(2015)::text, cvt.u(12))))->'results'->0->>'status'), 'accepted', 'editor with own device accepted');
-- an outsider cannot probe existence: re-pushing alice's op as dave is rejected, not duplicate
select cvt.as_user(cvt.u(4));
select cvt.assert_eq((public.push_operations(jsonb_build_array(pg_temp.op(1, null, null, null, 'create')))->'results'->0->>'status'), 'rejected', 'outsider cannot see duplicates');
-- argument validation
select cvt.expect_error($$select public.push_operations('{"a":1}')$$, '22023', 'ops must be array');
select cvt.expect_error($$select public.push_operations(null)$$, '22023', 'ops null');

-- pull: ordering, since, limit/paging, RLS
select cvt.as_user(cvt.u(3));
create temp table p1 as select public.pull_operations(cvt.u(100), 0, 100) as j;
grant select on p1 to authenticated;
select cvt.assert_eq((select jsonb_array_length(j->'operations') from p1), 6, 'viewer pulls all ops'); -- 1,2,3,4,15,21
select cvt.assert_eq((select array_agg((o->>'lamport')::int) from p1, jsonb_array_elements(j->'operations') o), array[1,2,3,4,15,21], 'ordered by lamport');
select cvt.assert_eq((select j->'operations'->0->>'created_at' from p1), '2026-12-21T10:00:01.250Z', 'timestamp format');
select cvt.assert_eq((select j->'operations'->0->>'branch_id' from p1), (select id::text from public.branches where workspace_id = cvt.u(100) and origin = 'main'), 'branch_id extension');
select cvt.assert((select j->'operations'->0 ? 'parent_version_id' and jsonb_typeof(j->'operations'->0->'parent_version_id') = 'null' from p1), 'null parent is explicit null');
select cvt.assert_eq((select (public.pull_operations(cvt.u(100), 3, 100)->'operations'->0->>'lamport')::int), 4, 'since is exclusive');
create temp table p2 as select public.pull_operations(cvt.u(100), 0, 4) as j;
grant select on p2 to authenticated;
select cvt.assert_eq((select jsonb_array_length(j->'operations') from p2), 4, 'limit honoured');
select cvt.assert_eq((select (j->>'has_more')::boolean from p2), true, 'has_more');
select cvt.assert_eq((select (j->>'next_since_lamport')::int from p2), 4, 'next_since_lamport');
select cvt.assert_eq((select (public.pull_operations(cvt.u(100), 4, 4)->>'has_more')::boolean), false, 'last page');
select cvt.assert_eq((select jsonb_array_length(public.pull_operations(cvt.u(100), 99, 10)->'operations')), 0, 'empty beyond end');
-- outsider gets nothing
select cvt.as_user(cvt.u(4));
select cvt.assert_eq((select jsonb_array_length(public.pull_operations(cvt.u(100), 0, 100)->'operations')), 0, 'outsider pulls nothing');
rollback;
