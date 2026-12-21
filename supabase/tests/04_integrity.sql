-- CHECK constraints, composite FKs, immutability, version parents, branch head.
begin;
\ir _fixture.sql
select cvt.as_admin();
insert into public.branches (id, workspace_id, name, origin, created_by) values
  (cvt.u(300), cvt.u(100), 'main', 'main', cvt.u(1)), (cvt.u(310), cvt.u(200), 'main', 'main', cvt.u(4));
create temp table cvt_ids (n int);  -- placeholder to prove DDL allowed for admin
drop table cvt_ids;

-- helper to insert a (version, operation) pair as the current caller in one go
create function pg_temp.mk(ws uuid, dev uuid, br uuid, vid uuid, oid uuid, parent uuid, lam bigint,
                           k text default 'create', pth text default 'a.txt', npth text default null,
                           h text default 'sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad') returns void
language plpgsql as $$
begin
  insert into public.versions (id, workspace_id, parent_ids, branch_id, operation_id, lamport)
    values (vid, ws, case when parent is null then '{}' else array[parent] end, br, oid, lam);
  insert into public.operations (id, workspace_id, device_id, kind, path, new_path, parent_version_id, version_id, after_hash, lamport, created_at, idempotency_key)
    values (oid, ws, dev, k, pth, npth, parent, vid, h, lam, now(), dev::text || ':' || lam);
end $$;
grant execute on function pg_temp.mk(uuid,uuid,uuid,uuid,uuid,uuid,bigint,text,text,text,text) to authenticated;
select cvt.as_admin();

select cvt.as_user(cvt.u(1));
select cvt.expect_ok($$select pg_temp.mk(cvt.u(100), cvt.u(11), cvt.u(300), cvt.u(501), cvt.u(401), null, 1)$$);
select cvt.expect_ok($$select pg_temp.mk(cvt.u(100), cvt.u(11), cvt.u(300), cvt.u(502), cvt.u(402), cvt.u(501), 2, 'edit')$$);

-- path checks
select cvt.expect_error($$select pg_temp.mk(cvt.u(100), cvt.u(11), cvt.u(300), cvt.u(503), cvt.u(403), cvt.u(502), 3, 'create', '/etc/passwd')$$, '23514', 'leading slash');
select cvt.expect_error($$select pg_temp.mk(cvt.u(100), cvt.u(11), cvt.u(300), cvt.u(503), cvt.u(403), cvt.u(502), 3, 'create', 'a/../b')$$, '23514', 'dotdot segment');
select cvt.expect_error($$select pg_temp.mk(cvt.u(100), cvt.u(11), cvt.u(300), cvt.u(503), cvt.u(403), cvt.u(502), 3, 'create', '..')$$, '23514', 'dotdot only');
select cvt.expect_error($$select pg_temp.mk(cvt.u(100), cvt.u(11), cvt.u(300), cvt.u(503), cvt.u(403), cvt.u(502), 3, 'create', 'a\b')$$, '23514', 'backslash');
select cvt.expect_error($$select pg_temp.mk(cvt.u(100), cvt.u(11), cvt.u(300), cvt.u(503), cvt.u(403), cvt.u(502), 3, 'create', 'C:/x')$$, '23514', 'drive prefix');
select cvt.expect_error($$select pg_temp.mk(cvt.u(100), cvt.u(11), cvt.u(300), cvt.u(503), cvt.u(403), cvt.u(502), 3, 'create', 'a//b')$$, '23514', 'empty segment');
select cvt.expect_error($$select pg_temp.mk(cvt.u(100), cvt.u(11), cvt.u(300), cvt.u(503), cvt.u(403), cvt.u(502), 3, 'create', '')$$, '23514', 'empty path');
select cvt.expect_ok($$select public.cv_valid_path('dir/sub dir/..hidden/file.v2.txt')$$);
select cvt.assert(public.cv_valid_path('dir/..hidden/f'), '..hidden is a legal name');
select cvt.assert(not public.cv_valid_path('x/./y'), 'dot segment rejected');
-- hash checks
select cvt.expect_error($$select pg_temp.mk(cvt.u(100), cvt.u(11), cvt.u(300), cvt.u(503), cvt.u(403), cvt.u(502), 3, 'create', 'a.txt', null, 'sha256:ABC')$$, '23514', 'short/uppercase hash');
select cvt.expect_error($$select pg_temp.mk(cvt.u(100), cvt.u(11), cvt.u(300), cvt.u(503), cvt.u(403), cvt.u(502), 3, 'create', 'a.txt', null, 'md5:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad')$$, '23514', 'wrong algo');
-- lamport
select cvt.expect_error($$select pg_temp.mk(cvt.u(100), cvt.u(11), cvt.u(300), cvt.u(503), cvt.u(403), cvt.u(502), 0)$$, '23514', 'lamport 0 rejected (idempotency/check)');
select cvt.expect_error($$insert into public.operations (id, workspace_id, device_id, kind, path, version_id, lamport, created_at, idempotency_key)
   values (cvt.u(404), cvt.u(100), cvt.u(11), 'create', 'x', cvt.u(502), -1, now(), cvt.u(11)::text || ':-1')$$, '23514', 'negative lamport');
-- kind-specific
select cvt.expect_error($$select pg_temp.mk(cvt.u(100), cvt.u(11), cvt.u(300), cvt.u(503), cvt.u(403), cvt.u(502), 3, 'rename')$$, '23514', 'rename needs new_path');
select cvt.expect_error($$select pg_temp.mk(cvt.u(100), cvt.u(11), cvt.u(300), cvt.u(503), cvt.u(403), cvt.u(502), 3, 'banana')$$, '23514', 'unknown kind');
select cvt.expect_error($$select pg_temp.mk(cvt.u(100), cvt.u(11), cvt.u(300), cvt.u(503), cvt.u(403), cvt.u(502), 3, 'restore')$$, '23514', 'restore needs source version');
-- idempotency key must equal device:lamport and be unique per workspace
select cvt.expect_error($$insert into public.operations (id, workspace_id, device_id, kind, path, version_id, lamport, created_at, idempotency_key)
   values (cvt.u(405), cvt.u(100), cvt.u(11), 'create', 'x', cvt.u(502), 7, now(), 'wrong-key')$$, '23514', 'key format');
select cvt.expect_error($$insert into public.operations (id, workspace_id, device_id, kind, path, version_id, lamport, created_at, idempotency_key)
   values (cvt.u(406), cvt.u(100), cvt.u(11), 'create', 'x', cvt.u(509), 2, now(), cvt.u(11)::text || ':2')$$, '23505', 'duplicate idempotency key');

-- composite FK: parent in another workspace is impossible
select cvt.as_admin();
select pg_temp.mk(cvt.u(200), cvt.u(14), cvt.u(310), cvt.u(601), cvt.u(701), null, 1);
select cvt.as_user(cvt.u(1));
select cvt.expect_error($$select pg_temp.mk(cvt.u(100), cvt.u(11), cvt.u(300), cvt.u(504), cvt.u(404), cvt.u(601), 3, 'edit')$$, '23503', 'op parent from other workspace');
select cvt.expect_error($$insert into public.versions (id, workspace_id, parent_ids, branch_id, lamport) values (cvt.u(505), cvt.u(100), array[cvt.u(601)], cvt.u(300), 3)$$, '23503', 'version parent from other workspace');
select cvt.expect_error($$insert into public.versions (id, workspace_id, branch_id, lamport) values (cvt.u(506), cvt.u(100), cvt.u(310), 3)$$, '23503', 'version on other workspace branch');
select cvt.expect_error($$insert into public.versions (id, workspace_id, parent_ids, branch_id, lamport) values (cvt.u(507), cvt.u(100), array[cvt.u(999)], cvt.u(300), 3)$$, '23503', 'missing parent');
-- parents <= 2
select cvt.expect_ok($$insert into public.versions (id, workspace_id, parent_ids, branch_id, lamport) values (cvt.u(508), cvt.u(100), array[cvt.u(501), cvt.u(502)], cvt.u(300), 3)$$);
select cvt.expect_error($$insert into public.versions (id, workspace_id, parent_ids, branch_id, lamport) values (cvt.u(509), cvt.u(100), array[cvt.u(501), cvt.u(502), cvt.u(508)], cvt.u(300), 4)$$, '23514', 'three parents');
select cvt.expect_error($$insert into public.versions (id, workspace_id, parent_ids, branch_id, lamport) values (cvt.u(509), cvt.u(100), array[cvt.u(501), cvt.u(501)], cvt.u(300), 4)$$, '23514', 'duplicate parents');
select cvt.expect_error($$insert into public.versions (id, workspace_id, branch_id, lamport) values (cvt.u(509), cvt.u(100), cvt.u(300), -1)$$, '23514', 'version lamport < 0');

-- immutability for regular users (even workspace owners)
select cvt.expect_error($$update public.operations set path = 'zzz' where id = cvt.u(401)$$, '42501', 'no update privilege on operations');
select cvt.assert_eq((select path::text from public.operations where id = cvt.u(401)), 'a.txt', 'op unchanged');
select cvt.expect_error($$delete from public.operations where id = cvt.u(401)$$, '42501', 'no delete privilege on operations');
select cvt.expect_error($$update public.versions set label = 'x' where id = cvt.u(501)$$, '42501', 'no update privilege on versions');
-- Even superuser-level (no RLS) updates are blocked by triggers:
select cvt.as_admin();
select cvt.expect_error($$update public.operations set path = 'zzz' where id = cvt.u(401)$$, '23001', 'trigger blocks update for admin');
select cvt.expect_error($$delete from public.operations where id = cvt.u(401)$$, '23001', 'trigger blocks delete for admin');
select cvt.expect_error($$update public.versions set label = 'x' where id = cvt.u(501)$$, '23001', 'trigger blocks version update');
select cvt.expect_error($$delete from public.versions where id = cvt.u(501)$$, '23001', 'trigger blocks version delete');
set constraints all immediate; -- flush deferred circular-FK checks (all satisfied)
set constraints all deferred;
-- (TRUNCATE is additionally impossible on FK-referenced tables; the guard trigger is defense in depth)
select cvt.assert((select count(*) from pg_trigger where tgname in ('operations_no_truncate','versions_no_truncate','manifests_no_truncate')) = 3, 'truncate guards installed');
-- service role may correct data
select cvt.as_service();
select cvt.expect_ok($$update public.versions set label = 'fixed by service' where id = cvt.u(501)$$);
select cvt.assert_eq((select label from public.versions where id = cvt.u(501)), 'fixed by service', 'service role update works');

-- branch head cannot move backwards and cannot be cleared
select cvt.as_user(cvt.u(1));
select cvt.expect_ok($$update public.branches set head_version_id = cvt.u(502) where id = cvt.u(300)$$);
select cvt.expect_error($$update public.branches set head_version_id = cvt.u(501) where id = cvt.u(300)$$, '23001', 'no head regress');
select cvt.expect_error($$update public.branches set head_version_id = null where id = cvt.u(300)$$, '23001', 'no head clear');
select cvt.expect_error($$update public.branches set head_version_id = cvt.u(601) where id = cvt.u(300)$$, '23503', 'head in other workspace');
-- one main branch per workspace; unique names
select cvt.expect_error($$insert into public.branches (workspace_id, name, origin, created_by) values (cvt.u(100), 'main2', 'main', cvt.u(1))$$, '23505', 'single main branch');
select cvt.expect_error($$insert into public.branches (workspace_id, name, origin, created_by) values (cvt.u(100), 'main', 'user', cvt.u(1))$$, '23505', 'unique branch name');
select cvt.expect_error($$insert into public.branches (workspace_id, name, origin, created_by) values (cvt.u(100), 'z', 'weird', cvt.u(1))$$, '23514', 'branch origin enum');

-- manifests
select cvt.expect_ok($$insert into public.snapshot_manifests (id, workspace_id, entries, total_size, manifest_hash, created_by) values
  (cvt.u(800), cvt.u(100),
   '[{"path":"a.txt","size":3,"hash":"sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad","chunks":[{"hash":"sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad","offset":0,"size":3}]},
     {"path":"b/c.txt","size":4,"hash":"sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad","chunks":[]}]',
   7, 'sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad', cvt.u(1))$$);
select cvt.expect_error($$insert into public.snapshot_manifests (workspace_id, entries, total_size, manifest_hash, created_by) values (cvt.u(100),
  '[{"path":"../a","size":1,"hash":"sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad","chunks":[]}]', 1, 'sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad', cvt.u(1))$$, '23514', 'manifest path traversal');
select cvt.expect_error($$insert into public.snapshot_manifests (workspace_id, entries, total_size, manifest_hash, created_by) values (cvt.u(100),
  '[{"path":"b","size":1,"hash":"sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad","chunks":[]},{"path":"a","size":1,"hash":"sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad","chunks":[]}]', 2, 'sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad', cvt.u(1))$$, '23514', 'manifest entries unsorted');
select cvt.expect_error($$insert into public.snapshot_manifests (workspace_id, entries, total_size, manifest_hash, created_by) values (cvt.u(100), '[]', 5, 'sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad', cvt.u(1))$$, '23514', 'total_size mismatch');
select cvt.expect_error($$insert into public.snapshot_manifests (workspace_id, entries, total_size, manifest_hash, created_by) values (cvt.u(100), '{}', 0, 'sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad', cvt.u(1))$$, '23514', 'entries must be an array');
select cvt.expect_error($$insert into public.snapshot_manifests (workspace_id, entries, total_size, manifest_hash, created_by) values (cvt.u(100), '[]', 0, 'sha256:xyz', cvt.u(1))$$, '23514', 'manifest hash');
select cvt.expect_error($$update public.snapshot_manifests set total_size = 1 where id = cvt.u(800)$$, null, 'manifest immutable');
-- version may reference a manifest of its own workspace only
select cvt.expect_ok($$insert into public.versions (id, workspace_id, parent_ids, branch_id, manifest_id, lamport) values (cvt.u(510), cvt.u(100), array[cvt.u(502)], cvt.u(300), cvt.u(800), 9)$$);
rollback;
