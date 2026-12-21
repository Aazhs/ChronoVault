-- ChronoVault CV-09: sync RPCs (SECURITY INVOKER: RLS applies to every statement).

-- Operation row -> contract JSON (RFC 3339 UTC, millisecond precision).
-- branch_id is an extension field (ignored by readers that do not know it).
create function public.cv_operation_json(o public.operations)
returns jsonb
language sql
stable
as $$
  select jsonb_strip_nulls(jsonb_build_object(
    'id', o.id,
    'workspace_id', o.workspace_id,
    'device_id', o.device_id,
    'kind', o.kind,
    'path', o.path,
    'new_path', o.new_path,
    'parent_version_id', o.parent_version_id,
    'version_id', o.version_id,
    'before_hash', o.before_hash,
    'after_hash', o.after_hash,
    'restore_from_version_id', o.restore_from_version_id,
    'reverts_operation_id', o.reverts_operation_id,
    'lamport', o.lamport,
    'created_at', to_char(o.created_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'),
    'idempotency_key', o.idempotency_key
  ))
  -- null-valued contract fields are explicit nulls, not omitted
  || jsonb_build_object(
    'parent_version_id', o.parent_version_id,
    'before_hash', o.before_hash,
    'after_hash', o.after_hash,
    'branch_id', (select v.branch_id from public.versions v where v.workspace_id = o.workspace_id and v.id = o.version_id)
  );
$$;

-- push_operations(ops jsonb) -> {"results":[{index,id,idempotency_key,status,error?}], accepted, duplicate, rejected}
--   ops: JSON array (max 500) of Operation objects from the contract. Optional
--   extension fields per element: "branch_id" (defaults to the workspace's main
--   branch, created on demand), "label", "manifest_id".
--   status: accepted  - stored (version row created, branch head advanced when
--                       the op fast-forwards it)
--           duplicate - same id + idempotency_key already stored (no-op)
--           rejected  - validation / integrity / permission failure; "error"
--                       carries {code (contracts/error_codes.md name), message, sqlstate}
create function public.push_operations(ops jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = public, pg_temp
as $$
declare
  rec record;
  e jsonb;
  results jsonb[] := '{}';
  v_idx int;
  v_ws uuid;
  v_id uuid;
  v_key text;
  v_branch uuid;
  v_version uuid;
  v_parent uuid;
  v_lamport bigint;
  v_created timestamptz;
  v_exist record;
  n_acc int := 0;
  n_dup int := 0;
  n_rej int := 0;
  uuid_re constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_code text;
  v_state text;
  v_msg text;
  v_status text;
begin
  if ops is null or jsonb_typeof(ops) <> 'array' then
    raise exception 'ops must be a JSON array' using errcode = '22023';
  end if;
  if jsonb_array_length(ops) > 500 then
    raise exception 'at most 500 operations per push' using errcode = '22023';
  end if;

  for rec in
    select x.value as op, (x.ordinality - 1)::int as idx
    from jsonb_array_elements(ops) with ordinality x
    order by case when jsonb_typeof(x.value) = 'object' and x.value ->> 'lamport' ~ '^[0-9]{1,18}$'
                  then (x.value ->> 'lamport')::bigint else 0 end,
             x.ordinality
  loop
    e := rec.op;
    v_idx := rec.idx;
    v_status := null; v_code := null; v_msg := null; v_state := null;
    v_id := null; v_key := null;
    begin
      if jsonb_typeof(e) <> 'object' then
        raise exception 'operation must be a JSON object' using errcode = '22023';
      end if;
      if coalesce(e ->> 'id', '') !~ uuid_re or coalesce(e ->> 'workspace_id', '') !~ uuid_re
         or coalesce(e ->> 'device_id', '') !~ uuid_re or coalesce(e ->> 'version_id', '') !~ uuid_re
         or (e ? 'parent_version_id' and jsonb_typeof(e -> 'parent_version_id') <> 'null'
             and coalesce(e ->> 'parent_version_id', '') !~ uuid_re)
         or (e ? 'branch_id' and coalesce(e ->> 'branch_id', '') !~ uuid_re) then
        raise exception 'ids must be lowercase canonical UUIDs' using errcode = '22023';
      end if;
      if coalesce(e ->> 'lamport', '') !~ '^[0-9]{1,18}$' or jsonb_typeof(e -> 'lamport') <> 'number' then
        raise exception 'lamport must be a positive integer' using errcode = '22023';
      end if;

      v_id := (e ->> 'id')::uuid;
      v_ws := (e ->> 'workspace_id')::uuid;
      v_key := e ->> 'idempotency_key';
      v_version := (e ->> 'version_id')::uuid;
      v_parent := nullif(e ->> 'parent_version_id', '')::uuid;
      v_lamport := (e ->> 'lamport')::bigint;
      v_created := (e ->> 'created_at')::timestamptz;

      -- Idempotency: same id + key already stored => duplicate.
      select o.id, o.idempotency_key into v_exist
        from public.operations o
        where o.workspace_id = v_ws and (o.id = v_id or o.idempotency_key = v_key)
        limit 1;
      if found then
        if v_exist.id = v_id and v_exist.idempotency_key = v_key then
          v_status := 'duplicate';
        else
          raise exception 'id or idempotency_key already used by a different operation' using errcode = '23505';
        end if;
      else
        -- Branch: explicit, else the workspace main branch (created on demand).
        v_branch := (e ->> 'branch_id')::uuid;
        if v_branch is null then
          select b.id into v_branch from public.branches b where b.workspace_id = v_ws and b.origin = 'main';
          if v_branch is null then
            insert into public.branches (workspace_id, name, origin)
            values (v_ws, 'main', 'main') returning id into v_branch;
          end if;
        end if;

        insert into public.versions (id, workspace_id, parent_ids, branch_id, operation_id, manifest_id, label, lamport, created_at)
        values (v_version, v_ws,
                case when v_parent is null then '{}'::uuid[] else array[v_parent] end,
                v_branch, v_id, nullif(e ->> 'manifest_id', '')::uuid, e ->> 'label', v_lamport, v_created)
        on conflict (id) do nothing;

        insert into public.operations (id, workspace_id, device_id, kind, path, new_path, parent_version_id, version_id,
                                       before_hash, after_hash, restore_from_version_id, reverts_operation_id,
                                       lamport, created_at, idempotency_key)
        values (v_id, v_ws, (e ->> 'device_id')::uuid, e ->> 'kind', e ->> 'path', e ->> 'new_path', v_parent, v_version,
                e ->> 'before_hash', e ->> 'after_hash', nullif(e ->> 'restore_from_version_id', '')::uuid,
                nullif(e ->> 'reverts_operation_id', '')::uuid, v_lamport, v_created, v_key);

        -- Fast-forward the branch head when the op builds on it.
        update public.branches b set head_version_id = v_version
          where b.id = v_branch and b.workspace_id = v_ws
            and (b.head_version_id is null
                 or (b.head_version_id = v_parent
                     and v_lamport >= coalesce((select hv.lamport from public.versions hv where hv.id = b.head_version_id), 0)));

        -- Verify the deferred circular references now so failures reject only this op.
        set constraints all immediate;
        set constraints all deferred;
        v_status := 'accepted';
      end if;
    exception when others then
      get stacked diagnostics v_state = returned_sqlstate, v_msg = message_text;
      v_status := 'rejected';
      v_code := case
        when v_state = '23505' then 'already_exists'
        when v_state in ('23503', 'P0001') then 'integrity_failure'
        when v_state = '42501' then 'invalid_state'
        when v_state in ('23514', '22P02', '22023', '23502', '22007', '22008', '22003', '22001') then 'invalid_argument'
        when v_state = '23001' then 'invalid_state'
        else 'internal'
      end;
      if v_state = '42501' then v_msg := 'permission denied (not an editor of this workspace, or device not owned by caller)'; end if;
    end;

    if v_status = 'accepted' then n_acc := n_acc + 1;
    elsif v_status = 'duplicate' then n_dup := n_dup + 1;
    else n_rej := n_rej + 1; end if;

    results := results || jsonb_strip_nulls(jsonb_build_object(
      'index', v_idx,
      'id', v_id,
      'idempotency_key', v_key,
      'status', v_status,
      'error', case when v_status = 'rejected'
                    then jsonb_build_object('code', v_code, 'message', v_msg, 'sqlstate', v_state) end));
  end loop;

  return jsonb_build_object(
    'results', coalesce((select jsonb_agg(r order by (r ->> 'index')::int) from unnest(results) r), '[]'::jsonb),
    'accepted', n_acc, 'duplicate', n_dup, 'rejected', n_rej);
end;
$$;

-- pull_operations(ws, since_lamport, limit) -> {"operations":[...], "has_more":bool, "next_since_lamport":n}
--   Returns operations with lamport > since_lamport ordered by (lamport, id),
--   at most `limit` (clamped to 1..1000). Concurrent devices may share a lamport
--   value, so clients should apply idempotently (by id) and, when has_more is
--   true, continue from next_since_lamport - 1 to never skip a tied lamport.
create function public.pull_operations(ws uuid, since_lamport bigint default 0, "limit" int default 500)
returns jsonb
language plpgsql
security invoker
stable
set search_path = public, pg_temp
as $$
declare
  lim int := least(greatest(coalesce("limit", 500), 1), 1000);
  rows jsonb;
  cnt int;
  last_l bigint;
begin
  select coalesce(jsonb_agg(public.cv_operation_json(o) order by o.lamport, o.id), '[]'::jsonb),
         count(*), max(o.lamport)
    into rows, cnt, last_l
  from (
    select * from public.operations o
    where o.workspace_id = ws and o.lamport > coalesce(since_lamport, 0)
    order by o.lamport, o.id
    limit lim + 1
  ) o;
  if cnt > lim then
    rows := rows - lim; -- drop the probe row (last element)
    last_l := (rows -> (lim - 1) ->> 'lamport')::bigint;
    return jsonb_build_object('operations', rows, 'has_more', true, 'next_since_lamport', last_l);
  end if;
  return jsonb_build_object('operations', rows, 'has_more', false,
                            'next_since_lamport', coalesce(last_l, coalesce(since_lamport, 0)));
end;
$$;

revoke all on function public.cv_operation_json(public.operations) from public, anon;
revoke all on function public.push_operations(jsonb) from public, anon;
revoke all on function public.pull_operations(uuid, bigint, int) from public, anon;
grant execute on function public.cv_operation_json(public.operations) to authenticated, service_role;
grant execute on function public.push_operations(jsonb) to authenticated, service_role;
grant execute on function public.pull_operations(uuid, bigint, int) to authenticated, service_role;
