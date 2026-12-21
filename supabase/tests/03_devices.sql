-- Devices: strictly per user; operations must reference an owned device.
begin;
\ir _fixture.sql

select cvt.as_user(cvt.u(1));
select cvt.assert_eq(cvt.count_of('select 1 from public.devices'), 1::bigint, 'alice sees only her device');
select cvt.expect_ok($$insert into public.devices (name, platform) values ('alice-phone', 'ios')$$);
select cvt.assert_eq((select user_id from public.devices where name = 'alice-phone'), cvt.u(1), 'user_id defaults to caller');
select cvt.expect_error($$insert into public.devices (user_id, name) values (cvt.u(2), 'spoofed')$$, '42501', 'cannot register device for another user');
select cvt.expect_error($$insert into public.devices (name, platform) values ('x', 'plan9')$$, '23514', 'invalid platform');
select cvt.expect_error($$update public.devices set user_id = cvt.u(2) where id = cvt.u(11)$$, '42501', 'user_id not updatable');
select cvt.assert_eq(cvt.affected($$update public.devices set name = 'hack' where id = cvt.u(12)$$), 0::bigint, 'cannot rename others device');
select cvt.assert_eq(cvt.affected($$delete from public.devices where id = cvt.u(12)$$), 0::bigint, 'cannot delete others device');
select cvt.expect_ok($$update public.devices set last_seen_at = now(), public_key = 'placeholder' where id = cvt.u(11)$$);

-- operation referencing someone else's device is rejected by RLS
select cvt.as_user(cvt.u(2));
select cvt.expect_ok($$insert into public.branches (id, workspace_id, name, origin, created_by) values (cvt.u(300), cvt.u(100), 'main', 'main', cvt.u(2))$$);
select cvt.expect_ok($$insert into public.versions (id, workspace_id, branch_id, operation_id, lamport) values (cvt.u(500), cvt.u(100), cvt.u(300), cvt.u(400), 1)$$);
select cvt.expect_error($$insert into public.operations (id, workspace_id, device_id, kind, path, version_id, lamport, created_at, idempotency_key)
   values (cvt.u(400), cvt.u(100), cvt.u(11), 'create', 'a.txt', cvt.u(500), 1, now(), cvt.u(11)::text || ':1')$$, '42501', 'op with foreign device');

-- sync cursors: own device only
select cvt.as_user(cvt.u(2));
select cvt.expect_ok($$insert into public.sync_cursors (device_id, workspace_id, last_pulled_lamport) values (cvt.u(12), cvt.u(100), 5)$$);
select cvt.expect_error($$insert into public.sync_cursors (device_id, workspace_id) values (cvt.u(11), cvt.u(100))$$, null, 'cursor for another users device');
select cvt.as_user(cvt.u(1));
select cvt.assert_eq(cvt.count_of('select 1 from public.sync_cursors'), 0::bigint, 'cursors are private');
rollback;
