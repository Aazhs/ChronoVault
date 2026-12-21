-- ChronoVault CV-09: shared domains and helper functions.
-- Mirrors contracts/operation.schema.json (M1, version 1).

-- Content hash: 'sha256:<64 lowercase hex>'.
create domain public.cv_content_hash as text
  check (value ~ '^sha256:[0-9a-f]{64}$');

-- Canonical workspace-relative POSIX path. Rejects: empty, leading '/',
-- backslashes, control chars, '.'/'..' segments, empty segments, trailing '/',
-- and Windows drive prefixes ("C:").
create function public.cv_valid_path(p text)
returns boolean
language sql
immutable
parallel safe
as $$
  select p is not null
    and length(p) between 1 and 4096
    and p !~ '^/'
    and position(E'\\' in p) = 0
    and p !~ '[[:cntrl:]]'
    and p !~ '(^|/)\.\.?(/|$)'
    and p !~ '//'
    and p !~ '/$'
    and p !~ '^[A-Za-z]:';
$$;

create domain public.cv_rel_path as text
  check (value is null or public.cv_valid_path(value));

create function public.cv_set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

-- True when the caller is the trusted backend (service role). Used by the
-- immutability triggers; PostgREST sets both the DB role and the JWT role.
create function public.cv_is_service_role()
returns boolean
language sql
stable
as $$
  select current_user = 'service_role' or coalesce(auth.role(), '') = 'service_role';
$$;

-- Validates SnapshotManifest.entries: array of ManifestEntry sorted strictly by
-- path (byte order). Returns false instead of raising on malformed input.
create function public.cv_valid_manifest_entries(e jsonb)
returns boolean
language plpgsql
immutable
as $$
declare
  ent jsonb;
  ch jsonb;
  prev text := null;
  cur text;
begin
  if e is null or jsonb_typeof(e) <> 'array' then
    return false;
  end if;
  for ent in select value from jsonb_array_elements(e) loop
    if jsonb_typeof(ent) <> 'object' then return false; end if;
    if jsonb_typeof(ent->'path') <> 'string' or not public.cv_valid_path(ent->>'path') then return false; end if;
    if jsonb_typeof(ent->'size') <> 'number' or (ent->>'size') !~ '^[0-9]{1,15}$' then return false; end if;
    if jsonb_typeof(ent->'hash') <> 'string' or (ent->>'hash') !~ '^sha256:[0-9a-f]{64}$' then return false; end if;
    if jsonb_typeof(ent->'chunks') <> 'array' then return false; end if;
    cur := ent->>'path';
    if prev is not null and cur collate "C" <= prev collate "C" then return false; end if;
    prev := cur;
    for ch in select value from jsonb_array_elements(ent->'chunks') loop
      if jsonb_typeof(ch) <> 'object' then return false; end if;
      if jsonb_typeof(ch->'hash') <> 'string' or (ch->>'hash') !~ '^sha256:[0-9a-f]{64}$' then return false; end if;
      if jsonb_typeof(ch->'offset') <> 'number' or (ch->>'offset') !~ '^[0-9]{1,15}$' then return false; end if;
      if jsonb_typeof(ch->'size') <> 'number' or (ch->>'size') !~ '^[0-9]{1,15}$' then return false; end if;
    end loop;
  end loop;
  return true;
end;
$$;

-- Sum of entry sizes; -1 when the entries are not valid (so CHECKs fail cleanly).
create function public.cv_manifest_total_size(e jsonb)
returns bigint
language sql
immutable
as $$
  select case when public.cv_valid_manifest_entries(e)
              then (select coalesce(sum((x ->> 'size')::bigint), 0)::bigint from jsonb_array_elements(e) x)
              else -1 end;
$$;
