// Live end-to-end test against a real Supabase project (milestone M3):
// two devices with the native core sync history and file content through
// Postgres RPCs, Storage and RLS, and the AI review Edge Function answers.
//
// Opt-in only. Needs:
//   CV_LIVE_SUPABASE=1 SUPABASE_URL=... SUPABASE_ANON_KEY=...
//   CV_LIVE_EMAIL_A / CV_LIVE_EMAIL_B / CV_LIVE_PASSWORD (existing, confirmed
//   users; scripts/live_smoke.sh creates and deletes throwaway ones)
//   libchronovault (CHRONOVAULT_LIB or a repo build folder)
@TestOn('vm')
@Tags(['live'])
library;

import 'dart:io';

import 'package:chronovault/cloud/supabase_cloud_repository.dart';
import 'package:chronovault/cloud/sync_engine.dart';
import 'package:chronovault/core/contracts/contracts.dart';
import 'package:chronovault/core/ffi/ffi_core_service.dart';
import 'package:chronovault/review/review_models.dart';
import 'package:chronovault/review/review_provider.dart';
import 'package:chronovault/security/workspace_key.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../core/ffi_core_service_test.dart' show findLibrary;

void main() {
  final env = Platform.environment;
  final lib = findLibrary();
  final skip = env['CV_LIVE_SUPABASE'] != '1'
      ? 'set CV_LIVE_SUPABASE=1 to run against a real project'
      : lib == null
      ? 'libchronovault not built'
      : null;

  test(
    'two devices sync through real Supabase',
    () async {
      final url = env['SUPABASE_URL']!;
      final key = env['SUPABASE_ANON_KEY']!;
      final password = env['CV_LIVE_PASSWORD']!;
      final tmp = await Directory.systemTemp.createTemp('cv_live_');
      final cores = <FfiCoreService>[];
      addTearDown(() async {
        for (final c in cores) {
          await c.dispose();
        }
        await tmp.delete(recursive: true);
      });

      late String recovery;
      Future<(FfiCoreService, SupabaseCloudRepository, SyncEngine, String)>
      device(String name, String email, {String? ws}) async {
        final core = FfiCoreService(libraryPath: lib);
        cores.add(core);
        final root = p.join(tmp.path, name, 'ws');
        final state = p.join(tmp.path, name, 'state');
        Directory(root).createSync(recursive: true);
        Directory(state).createSync(recursive: true);
        final info = await core.open(
          workspaceRoot: root,
          stateDir: state,
          deviceId: const Uuid().v4(),
          workspaceId: ws,
        );
        final client = SupabaseClient(
          url,
          key,
          authOptions: const AuthClientOptions(
            authFlowType: AuthFlowType.implicit,
          ),
        );
        final repo = SupabaseCloudRepository(client);
        await repo.signIn(email: email, password: password);
        await repo.registerDevice(
          deviceId: info.deviceId,
          name: 'live-test-$name',
          platform: 'macos',
        );
        if (ws == null) {
          recovery = (await WorkspaceKey.generate(info.workspaceId))
              .exportRecovery();
        }
        final engine = SyncEngine(
          cipher: AeadWorkspaceCipher(
            await WorkspaceKey.recover(info.workspaceId, recovery),
          ),
          core: core,
          cloud: repo,
          cursors: InMemoryCursorStore(),
          workspaceRoot: root,
          stateDir: state,
        );
        return (core, repo, engine, root);
      }

      final (coreA, repoA, syncA, _) = await device(
        'a',
        env['CV_LIVE_EMAIL_A']!,
      );
      final ws = (await coreA.workspaceInfo()).workspaceId;
      await repoA.createWorkspace(id: ws, name: 'live test ${DateTime.now()}');
      await coreA.execute(OperationRequest.create('notes/plan.md', '# Plan\n'));
      await coreA.execute(
        OperationRequest.edit('notes/plan.md', '# Plan\n- ship it\n'),
      );
      await coreA.execute(OperationRequest.create('todo.txt', 'one\n'));
      await coreA.execute(OperationRequest.rename('todo.txt', 'tasks.txt'));
      final ra = await syncA.syncOnce(ws);
      expect(
        ra.rejected,
        isEmpty,
        reason: '${ra.rejected.map((r) => r.message)}',
      );
      expect(ra.pushed, 4);
      expect(ra.blobsUploaded, 2);

      // Invite B as editor, B opens the workspace on a second device.
      await repoA.inviteMember(ws, env['CV_LIVE_EMAIL_B']!, 'editor');
      final members = await repoA.listMembers(ws);
      expect(members.length, 2);
      final (coreB, repoB, syncB, rootB) = await device(
        'b',
        env['CV_LIVE_EMAIL_B']!,
        ws: ws,
      );
      expect((await repoB.listWorkspaces()).map((w) => w.id), contains(ws));
      final rb = await syncB.syncOnce(ws);
      expect(rb.imported, 4);
      expect(
        File(p.join(rootB, 'notes/plan.md')).readAsStringSync(),
        '# Plan\n- ship it\n',
      );
      expect(File(p.join(rootB, 'tasks.txt')).readAsStringSync(), 'one\n');
      expect((await coreB.verify()).ok, isTrue);

      // B edits; A receives it. Then a deliberate conflict becomes a branch.
      await coreB.execute(OperationRequest.edit('tasks.txt', 'one\ntwo\n'));
      expect((await syncB.syncOnce(ws)).pushed, 1);
      expect((await syncA.syncOnce(ws)).imported, 1);
      await coreA.execute(OperationRequest.edit('tasks.txt', 'A wins\n'));
      await coreB.execute(OperationRequest.edit('tasks.txt', 'B wins\n'));
      await syncA.syncOnce(ws);
      final conflict = await syncB.syncOnce(ws);
      expect(conflict.conflictBranches, hasLength(1));
      expect(File(p.join(rootB, 'tasks.txt')).readAsStringSync(), 'B wins\n');

      // AI review through the Edge Function (Gemini), advisory JSON only.
      final h = await coreA.history();
      final head = h.versionById(h.head)!;
      final cmp = await coreA.compare(head.firstParentId!, head.id);
      final request = ReviewRequest.fromComparison(cmp, workspaceId: ws);
      final review = await CloudReviewProvider(repoA).review(request);
      expect(review.summary, isNotEmpty);
      expect(review.provider, 'google-gemini');
      // Second call is served from the version_reviews cache.
      final again = await CloudReviewProvider(repoA).review(request);
      expect(again.cached, isTrue);

      await repoA.signOut();
      await repoB.signOut();
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
