-- CV-14: version_hash is stored from pushes, returned by pulls, optional, and append-only.
begin;
\ir _fixture.sql

create function pg_temp.op(n int, parent text default null, extra jsonb default '{}') returns jsonb
language sql as $$
  select jsonb_build_object(
    'id', cvt.u(1000 + n), 'workspace_id', cvt.u(100), 'device_id', cvt.u(11),
    'kind', 'create', 'path', 'h' || n || '.md', 'parent_version_id', parent,
    'version_id', cvt.u(2000 + n),
    'after_hash', 'sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    'lamport', n, 'created_at', '2026-12-21T10:00:0' || n || '.250Z',
    'idempotency_key', cvt.u(11)::text || ':' || n) || extra $$;
grant execute on function pg_temp.op(int, text, jsonb) to authenticated;

select cvt.as_user(cvt.u(1));
create temp table r as select public.push_operations(jsonb_build_array(
  pg_temp.op(1, null, jsonb_build_object('version_hash', 'sha256:' || repeat('a', 64))),
  pg_temp.op(2, cvt.u(2001)::text),                                         -- older clients: no hash
  pg_temp.op(3, cvt.u(2002)::text, '{"version_hash":"sha256:XYZ"}'))) as j; -- malformed hash
grant select on r to authenticated;
select cvt.assert_eq((select j->'results'->0->>'status' from r), 'accepted', 'op with version_hash accepted');
select cvt.assert_eq((select j->'results'->1->>'status' from r), 'accepted', 'op without version_hash still accepted');
select cvt.assert_eq((select j->'results'->2->>'status' from r), 'rejected', 'malformed version_hash rejected');
select cvt.assert_eq((select j->'results'->2->'error'->>'code' from r), 'invalid_argument', 'malformed hash code');

select cvt.assert_eq((select version_hash::text from public.operations where id = cvt.u(1001)), 'sha256:' || repeat('a', 64), 'operation stores claim');
select cvt.assert_eq((select version_hash::text from public.versions where id = cvt.u(2001)), 'sha256:' || repeat('a', 64), 'version stores claim');
select cvt.assert((select version_hash is null from public.operations where id = cvt.u(1002)), 'absent claim stays null');

-- Pull returns the field when present and omits it otherwise (contract: optional).
create temp table p as select public.pull_operations(cvt.u(100), 0, 10) as j;
grant select on p to authenticated;
select cvt.assert_eq((select j->'operations'->0->>'version_hash' from p), 'sha256:' || repeat('a', 64), 'pull returns version_hash');
select cvt.assert((select not (j->'operations'->1 ? 'version_hash') from p), 'pull omits absent version_hash');

-- Members cannot touch recorded rows at all (000003 append-only triggers).
select cvt.expect_error($q$update public.operations set version_hash = null where id = cvt.u(1001)$q$,
                        null, 'member cannot rewrite operation hash');

-- Write-once: not even the service role can change or clear a recorded hash...
select cvt.as_service();
select cvt.expect_error($q$update public.operations set version_hash = 'sha256:' || repeat('b', 64) where id = cvt.u(1001)$q$,
                        '23001', 'operation hash write-once');
select cvt.expect_error($q$update public.versions set version_hash = null where id = cvt.u(2001)$q$,
                        '23001', 'version hash cannot be cleared');
-- ...but it may backfill a row pushed without one (pre-CV-14 client).
select cvt.expect_ok($q$update public.versions set version_hash = 'sha256:' || repeat('c', 64) where id = cvt.u(2002)$q$);
select cvt.expect_error($q$update public.versions set version_hash = 'sha256:' || repeat('d', 64) where id = cvt.u(2002)$q$,
                        '23001', 'backfilled hash is then write-once too');
rollback;
