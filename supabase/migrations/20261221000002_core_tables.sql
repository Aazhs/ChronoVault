-- ChronoVault CV-09: core tables.
-- Cross-table references that must stay inside one workspace use composite FKs
-- (workspace_id, id) so cross-workspace links are impossible.
-- Inter-table composite FKs are NO ACTION; only workspace_id -> workspaces
-- cascades (deleting a workspace removes its whole history).

create table public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  display_name text not null default '' check (char_length(display_name) <= 100),
  avatar_url text check (avatar_url is null or char_length(avatar_url) <= 2048),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.workspaces (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 1 and 200),
  description text check (description is null or char_length(description) <= 2000),
  created_by uuid references auth.users (id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.workspace_members (
  workspace_id uuid not null references public.workspaces (id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  role text not null check (role in ('owner', 'editor', 'viewer')),
  created_at timestamptz not null default now(),
  primary key (workspace_id, user_id)
);

create table public.devices (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  name text not null check (char_length(name) between 1 and 100),
  platform text not null default 'other'
    check (platform in ('windows', 'macos', 'linux', 'ios', 'android', 'web', 'other')),
  public_key text check (public_key is null or char_length(public_key) <= 4096), -- placeholder for future device-key signing/encryption
  last_seen_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, user_id)
);

create table public.branches (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces (id) on delete cascade,
  name text not null check (char_length(name) between 1 and 128),
  head_version_id uuid, -- null only until the first version exists
  base_version_id uuid,
  origin text not null check (origin in ('main', 'user', 'conflict')),
  created_by uuid default auth.uid() references auth.users (id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (workspace_id, id),
  unique (workspace_id, name)
);
create unique index branches_one_main_per_workspace on public.branches (workspace_id) where origin = 'main';

create table public.snapshot_manifests (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces (id) on delete cascade,
  version_id uuid, -- informational back-reference (versions.manifest_id is authoritative)
  entries jsonb not null check (public.cv_valid_manifest_entries(entries)),
  total_size bigint not null check (total_size >= 0),
  manifest_hash public.cv_content_hash not null,
  created_by uuid default auth.uid() references auth.users (id) on delete set null,
  created_at timestamptz not null default now(),
  unique (workspace_id, id),
  check (total_size = public.cv_manifest_total_size(entries))
);

create table public.versions (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces (id) on delete cascade,
  parent_ids uuid[] not null default '{}'
    check (cardinality(parent_ids) <= 2
           and array_position(parent_ids, null) is null
           and (cardinality(parent_ids) < 2 or parent_ids[1] <> parent_ids[2])),
  branch_id uuid not null,
  operation_id uuid,
  manifest_id uuid,
  label text check (label is null or char_length(label) <= 500),
  lamport bigint not null check (lamport >= 0),
  created_at timestamptz not null default now(),
  unique (workspace_id, id),
  foreign key (workspace_id, branch_id) references public.branches (workspace_id, id),
  foreign key (workspace_id, manifest_id) references public.snapshot_manifests (workspace_id, id)
);

create table public.operations (
  id uuid primary key,
  workspace_id uuid not null references public.workspaces (id) on delete cascade,
  device_id uuid not null references public.devices (id) on delete restrict,
  kind text not null check (kind in ('create', 'edit', 'rename', 'move', 'delete', 'restore')),
  path public.cv_rel_path not null,
  new_path public.cv_rel_path,
  parent_version_id uuid,
  version_id uuid not null,
  before_hash public.cv_content_hash,
  after_hash public.cv_content_hash,
  restore_from_version_id uuid,
  reverts_operation_id uuid,
  lamport bigint not null check (lamport > 0),
  created_at timestamptz not null,
  received_at timestamptz not null default now(),
  idempotency_key text not null check (char_length(idempotency_key) between 1 and 200),
  unique (workspace_id, id),
  unique (workspace_id, idempotency_key),
  unique (workspace_id, version_id),
  check (idempotency_key = device_id::text || ':' || lamport::text),
  check ((kind in ('rename', 'move')) = (new_path is not null)),
  check ((kind = 'restore') = (restore_from_version_id is not null)),
  check (kind <> 'rename' or new_path <> path),
  foreign key (workspace_id, parent_version_id) references public.versions (workspace_id, id),
  foreign key (workspace_id, restore_from_version_id) references public.versions (workspace_id, id),
  foreign key (workspace_id, reverts_operation_id) references public.operations (workspace_id, id)
);

-- Circular references (version <-> operation, branch -> version) are
-- deferrable so a transaction (e.g. push_operations) can insert both sides.
alter table public.operations
  add constraint operations_version_fk foreign key (workspace_id, version_id)
  references public.versions (workspace_id, id) deferrable initially deferred;
alter table public.versions
  add constraint versions_operation_fk foreign key (workspace_id, operation_id)
  references public.operations (workspace_id, id) deferrable initially deferred;
alter table public.branches
  add constraint branches_head_fk foreign key (workspace_id, head_version_id)
  references public.versions (workspace_id, id) deferrable initially deferred;
alter table public.branches
  add constraint branches_base_fk foreign key (workspace_id, base_version_id)
  references public.versions (workspace_id, id) deferrable initially deferred;

create table public.version_reviews (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces (id) on delete cascade,
  from_version_id uuid not null,
  to_version_id uuid not null,
  provider text not null check (char_length(provider) between 1 and 100),
  model text not null check (char_length(model) between 1 and 200),
  prompt_version text not null check (char_length(prompt_version) between 1 and 100),
  status text not null default 'pending'
    check (status in ('pending', 'running', 'completed', 'failed', 'dismissed')),
  summary text check (summary is null or char_length(summary) <= 20000),
  changes jsonb not null default '[]' check (jsonb_typeof(changes) = 'array'),
  risks jsonb not null default '[]' check (jsonb_typeof(risks) = 'array'),
  recommendation text check (recommendation is null or char_length(recommendation) <= 4000),
  created_by uuid default auth.uid() references auth.users (id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (workspace_id, from_version_id) references public.versions (workspace_id, id),
  foreign key (workspace_id, to_version_id) references public.versions (workspace_id, id),
  check (from_version_id <> to_version_id),
  unique (from_version_id, to_version_id, provider, model, prompt_version)
);

create table public.sync_cursors (
  device_id uuid not null,
  user_id uuid not null default auth.uid(),
  workspace_id uuid not null references public.workspaces (id) on delete cascade,
  last_pulled_lamport bigint not null default 0 check (last_pulled_lamport >= 0),
  last_pushed_lamport bigint not null default 0 check (last_pushed_lamport >= 0),
  updated_at timestamptz not null default now(),
  primary key (device_id, workspace_id),
  foreign key (device_id, user_id) references public.devices (id, user_id) on delete cascade
);

-- Indexes (beyond PK/unique constraints).
create index operations_ws_lamport_idx on public.operations (workspace_id, lamport, id);
create index operations_ws_created_idx on public.operations (workspace_id, created_at);
create index operations_device_idx on public.operations (device_id);
create index operations_parent_idx on public.operations (workspace_id, parent_version_id);
create index versions_branch_idx on public.versions (workspace_id, branch_id, lamport);
create index versions_ws_created_idx on public.versions (workspace_id, created_at);
create index workspace_members_user_idx on public.workspace_members (user_id);
create index devices_user_idx on public.devices (user_id);
create index reviews_pair_idx on public.version_reviews (workspace_id, from_version_id, to_version_id);
create index reviews_to_idx on public.version_reviews (to_version_id);
create index manifests_ws_idx on public.snapshot_manifests (workspace_id, created_at);
create index branches_ws_idx on public.branches (workspace_id);
create index sync_cursors_user_idx on public.sync_cursors (user_id);

-- updated_at maintenance.
create trigger profiles_updated_at before update on public.profiles for each row execute function public.cv_set_updated_at();
create trigger workspaces_updated_at before update on public.workspaces for each row execute function public.cv_set_updated_at();
create trigger devices_updated_at before update on public.devices for each row execute function public.cv_set_updated_at();
create trigger branches_updated_at before update on public.branches for each row execute function public.cv_set_updated_at();
create trigger reviews_updated_at before update on public.version_reviews for each row execute function public.cv_set_updated_at();
create trigger sync_cursors_updated_at before update on public.sync_cursors for each row execute function public.cv_set_updated_at();
