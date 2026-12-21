-- TEST-ONLY fixture used by each test (inside its own transaction, rolled back).
-- users: 1=alice(owner of ws A), 2=bob(editor A), 3=carol(viewer A), 4=dave(owner of ws B, outsider to A)
-- devices: 11 alice, 12 bob, 13 carol, 14 dave
-- ws A = ...a0, ws B = ...b0
select cvt.as_admin();
insert into auth.users (id, email) values
  (cvt.u(1), 'alice@example.test'), (cvt.u(2), 'bob@example.test'),
  (cvt.u(3), 'carol@example.test'), (cvt.u(4), 'dave@example.test');
insert into public.devices (id, user_id, name, platform) values
  (cvt.u(11), cvt.u(1), 'alice-laptop', 'macos'), (cvt.u(12), cvt.u(2), 'bob-phone', 'android'),
  (cvt.u(13), cvt.u(3), 'carol-pc', 'windows'), (cvt.u(14), cvt.u(4), 'dave-pc', 'linux');

select cvt.as_user(cvt.u(1));
insert into public.workspaces (id, name, created_by) values (cvt.u(100), 'Workspace A', cvt.u(1));
select cvt.as_user(cvt.u(4));
insert into public.workspaces (id, name, created_by) values (cvt.u(200), 'Workspace B', cvt.u(4));
select cvt.as_user(cvt.u(1));
insert into public.workspace_members (workspace_id, user_id, role) values
  (cvt.u(100), cvt.u(2), 'editor'), (cvt.u(100), cvt.u(3), 'viewer');
select cvt.as_admin();
