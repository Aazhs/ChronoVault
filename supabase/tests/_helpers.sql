-- TEST-ONLY helpers (schema cvt). Loaded after the stubs and migrations.
create schema cvt;
grant usage on schema cvt to authenticated, anon, service_role;

-- Switch the simulated caller inside a transaction (equivalent to
-- `set local role authenticated; set local request.jwt.claims = ...`).
create function cvt.as_user(uid uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);
end $$;

create function cvt.as_service() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('role', 'service_role', true);
end $$;

create function cvt.as_anon() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', '{"role":"anon"}', true);
  perform set_config('role', 'anon', true);
end $$;

-- Back to the superuser used to load the schema (bypasses RLS) for fixtures.
create function cvt.as_admin() returns void language plpgsql as $$
begin
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
end $$;

create function cvt.assert(cond boolean, msg text) returns void language plpgsql as $$
begin
  if cond is not true then raise exception 'ASSERT FAILED: %', msg; end if;
end $$;

create function cvt.assert_eq(actual anyelement, expected anyelement, msg text) returns void language plpgsql as $$
begin
  if actual is distinct from expected then
    raise exception 'ASSERT FAILED: % (expected %, got %)', msg, expected, actual;
  end if;
end $$;

-- Run sql as the current caller; it must raise (optionally with this SQLSTATE).
create function cvt.expect_error(q text, expected_state text default null, msg text default null) returns void language plpgsql as $$
declare st text;
begin
  begin
    execute q;
  exception when others then
    get stacked diagnostics st = returned_sqlstate;
    if expected_state is not null and st <> expected_state then
      raise exception 'ASSERT FAILED: % -- expected SQLSTATE %, got % (%)', coalesce(msg, q), expected_state, st, sqlerrm;
    end if;
    return;
  end;
  raise exception 'ASSERT FAILED: expected error but succeeded: %', coalesce(msg, q);
end $$;

create function cvt.expect_ok(q text) returns void language plpgsql as $$
begin execute q; end $$;

-- Row count visible to the current caller.
create function cvt.count_of(q text) returns bigint language plpgsql as $$
declare n bigint;
begin execute 'select count(*) from (' || q || ') s' into n; return n; end $$;

-- Rows affected by a DML statement run as the current caller.
create function cvt.affected(q text) returns bigint language plpgsql as $$
declare n bigint;
begin execute q; get diagnostics n = row_count; return n; end $$;

-- Fixture ids.
create function cvt.u(n int) returns uuid language sql immutable as $$
  select ('00000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;

grant execute on all functions in schema cvt to authenticated, anon, service_role;
