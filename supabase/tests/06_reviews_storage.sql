-- Version reviews uniqueness/policies and storage policies on the snapshots bucket.
begin;
\ir _fixture.sql
select cvt.as_admin();
insert into public.branches (id, workspace_id, name, origin, created_by) values
  (cvt.u(300), cvt.u(100), 'main', 'main', cvt.u(1)), (cvt.u(310), cvt.u(200), 'main', 'main', cvt.u(4));
insert into public.versions (id, workspace_id, branch_id, lamport) values (cvt.u(501), cvt.u(100), cvt.u(300), 1);
insert into public.versions (id, workspace_id, parent_ids, branch_id, lamport) values (cvt.u(502), cvt.u(100), array[cvt.u(501)], cvt.u(300), 2);
insert into public.versions (id, workspace_id, branch_id, lamport) values (cvt.u(601), cvt.u(200), cvt.u(310), 1);

-- reviews
select cvt.as_user(cvt.u(2));
select cvt.expect_ok($$insert into public.version_reviews (id, workspace_id, from_version_id, to_version_id, provider, model, prompt_version, created_by)
   values (cvt.u(900), cvt.u(100), cvt.u(501), cvt.u(502), 'openai', 'm1', 'v1', cvt.u(2))$$);
select cvt.expect_error($$insert into public.version_reviews (workspace_id, from_version_id, to_version_id, provider, model, prompt_version, created_by)
   values (cvt.u(100), cvt.u(501), cvt.u(502), 'openai', 'm1', 'v1', cvt.u(2))$$, '23505', 'review unique per (from,to,provider,model,prompt_version)');
select cvt.expect_ok($$insert into public.version_reviews (workspace_id, from_version_id, to_version_id, provider, model, prompt_version, created_by)
   values (cvt.u(100), cvt.u(501), cvt.u(502), 'openai', 'm1', 'v2', cvt.u(2))$$);
select cvt.expect_ok($$insert into public.version_reviews (workspace_id, from_version_id, to_version_id, provider, model, prompt_version, created_by)
   values (cvt.u(100), cvt.u(501), cvt.u(502), 'local', 'm1', 'v1', cvt.u(2))$$);
select cvt.expect_error($$insert into public.version_reviews (workspace_id, from_version_id, to_version_id, provider, model, prompt_version, created_by)
   values (cvt.u(100), cvt.u(501), cvt.u(501), 'p', 'm', 'v', cvt.u(2))$$, '23514', 'from <> to');
select cvt.expect_error($$insert into public.version_reviews (workspace_id, from_version_id, to_version_id, provider, model, prompt_version, created_by)
   values (cvt.u(100), cvt.u(501), cvt.u(601), 'p', 'm', 'v', cvt.u(2))$$, '23503', 'review cannot span workspaces');
select cvt.expect_error($$insert into public.version_reviews (workspace_id, from_version_id, to_version_id, provider, model, prompt_version, status, created_by)
   values (cvt.u(100), cvt.u(501), cvt.u(502), 'p', 'm', 'v', 'bogus', cvt.u(2))$$, '23514', 'status enum');
select cvt.expect_error($$insert into public.version_reviews (workspace_id, from_version_id, to_version_id, provider, model, prompt_version, changes, created_by)
   values (cvt.u(100), cvt.u(501), cvt.u(502), 'p', 'm', 'v', '{"a":1}', cvt.u(2))$$, '23514', 'changes must be array');
select cvt.expect_ok($$update public.version_reviews set status = 'completed', summary = 'ok', risks = '[{"severity":"low"}]', recommendation = 'compare' where id = cvt.u(900)$$);
select cvt.expect_error($$update public.version_reviews set provider = 'x' where id = cvt.u(900)$$, '42501', 'provider/model/prompt not updatable');
-- viewer reads, cannot dismiss; other editor cannot touch bob's review; owner can
select cvt.as_user(cvt.u(3));
select cvt.assert_eq(cvt.count_of('select 1 from public.version_reviews'), 3::bigint, 'viewer reads reviews');
select cvt.assert_eq(cvt.affected($$update public.version_reviews set status = 'dismissed' where id = cvt.u(900)$$), 0::bigint, 'viewer cannot update review');
select cvt.assert_eq(cvt.affected($$delete from public.version_reviews where id = cvt.u(900)$$), 0::bigint, 'viewer cannot delete review');
select cvt.as_user(cvt.u(4));
select cvt.assert_eq(cvt.count_of('select 1 from public.version_reviews'), 0::bigint, 'outsider sees no reviews');
select cvt.as_user(cvt.u(1));
select cvt.expect_ok($$update public.version_reviews set status = 'dismissed' where id = cvt.u(900)$$);
select cvt.assert_eq(cvt.affected($$delete from public.version_reviews where id = cvt.u(900)$$), 1::bigint, 'owner deletes review (regenerate flow)');

-- storage
select cvt.as_admin();
select cvt.assert_eq((select public from storage.buckets where id = 'snapshots'), false, 'bucket is private');
select cvt.assert_eq(public.cv_storage_workspace_id(cvt.u(100)::text || '/sha256:' || repeat('a', 64)), cvt.u(100), 'path parser');
select cvt.assert(public.cv_storage_workspace_id('not-a-uuid/sha256:' || repeat('a', 64)) is null, 'bad ws folder -> null');
select cvt.assert(public.cv_storage_workspace_id(cvt.u(100)::text || '/../x') is null, 'bad file part -> null');

select cvt.as_user(cvt.u(2)); -- editor
select cvt.expect_ok(format($$insert into storage.objects (bucket_id, name, owner) values ('snapshots', %L, cvt.u(2))$$, cvt.u(100)::text || '/sha256:' || repeat('a', 64)));
select cvt.expect_ok(format($$insert into storage.objects (bucket_id, name, owner) values ('snapshots', %L, cvt.u(2))$$, cvt.u(100)::text || '/' || repeat('b', 64)));
select cvt.expect_error(format($$insert into storage.objects (bucket_id, name) values ('snapshots', %L)$$, cvt.u(200)::text || '/sha256:' || repeat('a', 64)), '42501', 'editor cannot write to other workspace');
select cvt.expect_error(format($$insert into storage.objects (bucket_id, name) values ('snapshots', %L)$$, cvt.u(100)::text || '/notahash'), '42501', 'path must follow convention');
select cvt.expect_error(format($$insert into storage.objects (bucket_id, name) values ('snapshots', %L)$$, 'loose-file'), '42501', 'no workspace folder');
select cvt.expect_error(format($$insert into storage.objects (bucket_id, name) values ('snapshots', %L)$$, cvt.u(100)::text || '/x/sha256:' || repeat('a', 64)), '42501', 'nested path rejected');
select cvt.expect_error(format($$insert into storage.objects (bucket_id, name) values ('other', %L)$$, cvt.u(100)::text || '/sha256:' || repeat('c', 64)), null, 'other bucket (no policy / fk)');
select cvt.assert_eq(cvt.count_of('select 1 from storage.objects'), 2::bigint, 'editor reads own objects');
select cvt.assert_eq(cvt.affected($$delete from storage.objects where bucket_id = 'snapshots'$$), 0::bigint, 'editor cannot delete');

select cvt.as_user(cvt.u(3)); -- viewer
select cvt.assert_eq(cvt.count_of('select 1 from storage.objects'), 2::bigint, 'viewer reads');
select cvt.expect_error(format($$insert into storage.objects (bucket_id, name) values ('snapshots', %L)$$, cvt.u(100)::text || '/sha256:' || repeat('d', 64)), '42501', 'viewer cannot write');

select cvt.as_user(cvt.u(4)); -- outsider
select cvt.assert_eq(cvt.count_of('select 1 from storage.objects'), 0::bigint, 'outsider reads nothing');
select cvt.expect_error(format($$insert into storage.objects (bucket_id, name) values ('snapshots', %L)$$, cvt.u(100)::text || '/sha256:' || repeat('d', 64)), '42501', 'outsider cannot write');
select cvt.as_anon();
select cvt.expect_error($$select * from storage.objects$$, '42501', 'anon no access');

select cvt.as_user(cvt.u(1)); -- owner deletes
select cvt.assert_eq(cvt.affected($$delete from storage.objects where bucket_id = 'snapshots'$$), 2::bigint, 'owner deletes blobs');
rollback;
