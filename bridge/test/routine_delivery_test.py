"""Staff-chat delivery and the repeated-failure rule, on a real receipt database."""
import importlib.util
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest

spec = importlib.util.spec_from_file_location('routine_delivery', Path(__file__).parents[1] / 'src/routines/delivery.py')
delivery = importlib.util.module_from_spec(spec)
spec.loader.exec_module(delivery)


class RoutineDeliveryTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.sent, self.notes, self.fixes = [], [], []
        self.clock = 1000.0

    def tearDown(self):
        self.temp.cleanup()

    def fix(self, profile, job, signature, content):
        self.fixes.append((profile, job['id'], signature))
        return 'BUS-900'

    def report(self, run='run-1', text='result', profile='laa-cpo', job='job-a', muted=False, for_failure=False):
        def write_note(body, key):
            self.notes.append((profile, body, key))
            return f'chat-{profile}'
        self.clock += 60
        return delivery.store_report({'id': job, 'name': 'Daily', 'execution_id': run}, text, profile,
                                     write_note=write_note, send=self.sent.append,
                                     receipt_path=self.root / 'n.db', muted=muted, for_failure=for_failure,
                                     fix=self.fix, now=lambda: self.clock)

    def test_report_goes_to_routines_as_the_staff_members_message(self):
        receipt = self.report(profile='laa-cfo')
        self.assertEqual(receipt['destination'], 'bot-chat:laa-cfo')  # the job's own target keys the receipt
        self.assertEqual(self.notes[0][0], 'laa-cfo')
        self.assertEqual(self.sent[0]['session_id'], 'chat-laa-cfo')
        self.assertEqual((self.sent[0]['profile'], self.sent[0]['speaker']), ('laa-monet', 'laa-cfo'))
        self.assertTrue(self.sent[0]['title'].startswith('Morgan'))

    def test_group_note_names_its_speaker_and_never_another_chat(self):
        written = []

        class Notes:
            @staticmethod
            def write_staff_note(home, chat, key, text, metadata):
                written.append((str(home), chat, key, metadata))
                return chat

        chat = delivery.write_group_note(self.root, 'body', 'k1', 'laa-cto', True, chat_of=lambda: 'routines-chat',
                                         notes=Notes)
        self.assertEqual(chat, 'routines-chat')
        meta = written[0][3]
        self.assertEqual((meta['speaker'], meta['laa_group'], meta['notification_category']),
                         ('laa-cto', 'routines', 'diagnostic'))
        self.assertTrue(meta['conduit_cron_report'])
        with self.assertRaises(LookupError):
            delivery.write_group_note(self.root, 'body', 'k2', 'laa-cto', chat_of=lambda: None, notes=Notes)
        self.assertEqual(len(written), 1)

    def test_retry_is_one_push_and_keeps_the_decision(self):
        self.report(text='障害: chrome_profile_access_denied', run='r1')
        self.report(text='障害: chrome_profile_access_denied', run='r1')
        self.assertEqual(len(self.sent), 1)
        self.assertEqual(self.fixes, [])

    def test_second_identical_failure_opens_a_fix_then_silence_then_recovery(self):
        fail = '障害: Chromeのデータを読めない（chrome_profile_access_denied）'
        first = self.report(run='r1', text=fail)
        self.assertEqual(first['outcome'], 'failure')
        second = self.report(run='r2', text=fail + ' 13:00')
        self.assertEqual(second['outcome'], 'fix_opened')
        self.assertIn('BUS-900', self.notes[-1][1])
        self.assertEqual(len(self.fixes), 1)
        third = self.report(run='r3', text=fail)
        self.assertEqual(third['status'], 'suppressed')
        self.assertEqual(len(self.sent), 2)
        ok = self.report(run='r4', text='新着なし')
        self.assertEqual(ok['outcome'], 'recovered')
        self.assertTrue(self.notes[-1][1].startswith('直りました（BUS-900）'))
        self.assertEqual(len(self.fixes), 1)

    def test_different_failure_starts_over(self):
        self.report(run='r1', text='障害: signed_out')
        self.assertEqual(self.report(run='r2', text='障害: chrome_unavailable')['outcome'], 'failure')
        self.assertEqual(self.fixes, [])

    def test_runtime_failure_counts_and_normal_text_does_not(self):
        self.assertIsNone(delivery.failure_signature('告。新着2件'))
        self.assertEqual(delivery.failure_signature('[CRON_FAILURE]\nscript_timeout after 180s'), 'script_timeout')
        self.assertIsNotNone(delivery.failure_signature('Job timed out', for_failure=True))
        self.assertEqual(delivery.failure_signature('障害: 画面を読めない（WINDOW_UNREADABLE／HTTP_503）'), 'WINDOW_UNREADABLE')

    def test_muted_job_stores_without_push(self):
        self.assertEqual(self.report(muted=True)['notification_status'], 'muted')
        self.assertEqual(self.sent, [])

    def test_digest_has_one_entry_per_staff(self):
        self.report(run='a', profile='laa-cpo')
        self.report(run='b', profile='laa-cpo', job='job-b', text='障害: signed_out')
        self.report(run='c', profile='laa-cso')
        staff = delivery.digest(self.root / 'n.db', 0)
        self.assertEqual(staff['laa-cpo']['runs'], 2)
        self.assertEqual(staff['laa-cpo']['failures'][0]['signature'], 'signed_out')
        self.assertEqual(staff['laa-cso']['runs'], 1)

    def test_work_run_model_lands_on_the_hermes_run_once(self):
        runs, home = self.root / 'run', self.root / 'home'
        runs.mkdir(); (home / 'cron').mkdir(parents=True)
        (runs / 'job-a.json').write_text(json.dumps({'at': 990.0, 'model': 'gpt-6.2-sol', 'provider': 'codex',
                                                     'effort': 'high', 'verified': True, 'requestId': 'r1'}))
        job = {'id': 'job-a', 'execution_id': 'e1', 'deliver': 'bot-chat:laa-cpo'}
        line = delivery.record_work_run(home, job, runs=runs, now=lambda: 1000.0)
        self.assertEqual((line['execution_id'], line['model'], line['reasoning_effort']), ('e1', 'gpt-6.2-sol', 'high'))
        self.assertIsNone(delivery.record_work_run(home, {**job, 'execution_id': 'e2'}, runs=runs, now=lambda: 1000.0))
        self.assertEqual(len((home / 'cron/usage_audit.jsonl').read_text().splitlines()), 1)

    def test_stale_work_run_is_not_claimed(self):
        runs = self.root / 'run'; runs.mkdir()
        (runs / 'job-a.json').write_text(json.dumps({'at': 0.0, 'model': 'x'}))
        self.assertIsNone(delivery.record_work_run(self.root, {'id': 'job-a', 'execution_id': 'e1'}, runs=runs, now=lambda: 5000.0))

    def test_notify_compress_shadow_records_once_and_never_changes_delivery(self):
        calls = []
        def shadow(**kwargs):
            calls.append(kwargs)
            return {'suggestion': 'drop', 'mayGate': True}
        def run(shadow_fn, run_id, db):
            notes, sent = [], []
            receipt = delivery.store_report({'id': 'job-s', 'name': 'Daily', 'execution_id': run_id}, 'result',
                                            'laa-cpo', write_note=lambda b, k: notes.append(b) or 'chat',
                                            send=sent.append, receipt_path=self.root / db,
                                            fix=self.fix, now=lambda: 1000.0, shadow=shadow_fn)
            return receipt, notes, sent
        plain = run(None, 'r1', 'plain.db')
        shadowed = run(shadow, 'r1', 'shadow.db')
        self.assertEqual(plain[1], shadowed[1], 'the shadow never alters the delivered text')
        self.assertEqual([e['body'] for e in plain[2]], [e['body'] for e in shadowed[2]])
        self.assertEqual(shadowed[0]['status'], 'shown')
        self.assertEqual(calls, [{'for_failure': False}])
        def broken(**kwargs):
            raise RuntimeError('d1 down')
        self.assertEqual(run(broken, 'r2', 'broken.db')[0]['status'], 'shown', 'a failing shadow never blocks delivery')

    def test_notify_compress_shadow_entry_is_synthetic_and_record_only(self):
        log = self.root / 'shadow.jsonl'
        seen = []
        def decider(payload):
            seen.append(payload)
            raise RuntimeError('offline')
        entry = delivery.shadow_notify_compress(for_failure=True, decider=decider, log_path=log, now=lambda: 5)
        self.assertEqual((entry['purpose'], entry['mode'], entry['mayGate'], entry['kind']),
                         ('notify-compress', 'shadow', False, 'routine'))
        line = json.loads(log.read_text().strip().splitlines()[-1])
        self.assertEqual(line['mode'], 'shadow')
        self.assertNotIn('result', log.read_text())

    def test_unknown_profile_is_refused(self):
        with self.assertRaises(ValueError):
            self.report(profile='laa-soap')

    def test_promoted_researcher_and_design_are_handled(self):
        self.assertTrue(delivery.handles('laa-researcher'))
        self.assertTrue(delivery.handles('laa-design'))
        self.assertEqual(delivery.STAFF['laa-researcher'], 'Fermi')
        self.assertEqual(delivery.STAFF['laa-design'], 'Iris')
        self.assertEqual(delivery.FIX_ROLE['laa-researcher'], 'CIO')
        self.assertEqual(delivery.FIX_ROLE['laa-design'], 'Monet')
        fermi = self.report(run='r-fermi', profile='laa-researcher')
        iris = self.report(run='r-iris', profile='laa-design')
        self.assertEqual(fermi['status'], 'shown')
        self.assertEqual(iris['status'], 'shown')
        self.assertTrue(self.sent[0]['title'].startswith('Fermi'))
        self.assertTrue(self.sent[1]['title'].startswith('Iris'))

    def test_schema_is_readable_by_plain_sqlite(self):
        self.report()
        with sqlite3.connect(self.root / 'n.db') as db:
            self.assertEqual(db.execute('SELECT outcome FROM routine_reports').fetchone()[0], 'shown')

    def test_noisy_daily_note_and_noop_reports_are_suppressed_unless_failure(self):
        def send_job(job_id, name, text, run, *, for_failure=False):
            def write_note(body, key):
                self.notes.append((job_id, body, key))
                return 'chat-routines'
            self.clock += 60
            return delivery.store_report({'id': job_id, 'name': name, 'execution_id': run}, text, 'laa-monet',
                                         write_note=write_note, send=self.sent.append,
                                         receipt_path=self.root / 'n.db', for_failure=for_failure,
                                         fix=self.fix, now=lambda: self.clock)

        daily = send_job('b52c802dd93e', 'Brainデイリーノート（毎時5分）', '2026-12-07 のデイリーノートを作成しました。', 'r-daily-1')
        self.assertEqual((daily['status'], daily['outcome']), ('suppressed', 'filtered'))
        self.assertEqual(self.notes, [])
        self.assertEqual(self.sent, [])

        noop = send_job('12cedeed7a93', '変更漏れ確認（毎日3:00）', '変更なし\n問題なし。\n以上です。', 'r-noop-1')
        self.assertEqual((noop['status'], noop['outcome']), ('suppressed', 'filtered'))
        self.assertEqual(self.notes, [])
        self.assertEqual(self.sent, [])

        # Failure on a noisy job is still important and must be shown.
        failed = send_job('b52c802dd93e', 'Brainデイリーノート（毎時5分）', '障害: disk_full', 'r-daily-fail', for_failure=True)
        self.assertEqual((failed['status'], failed['outcome']), ('shown', 'failure'))
        self.assertEqual(len(self.notes), 1)
        self.assertEqual(len(self.sent), 1)

    def test_concise_formatting_keeps_essential_content_and_cleans_name(self):
        self.assertEqual(delivery.clean_job_name('Monet｜朝のブリーフ（メール・予定・判断ボード・社長タスク）'), '朝のブリーフ（メール・予定・判断ボード・社長タスク）')
        self.assertEqual(delivery.clean_job_name('変更漏れ確認（毎日3:00）'), '変更漏れ確認')
        self.assertEqual(delivery.clean_job_name('更新確認（金4:30）'), '更新確認')

        verbose = (
            '## 概要\n'
            '---\n'
            '| 期限 | 残日数 | 分類 | 対象 |\n'
            '|---|---|---|---|\n'
            '| 2026-12-10 | D-4 | 現職 | 年末調整提出 |\n'
            '| 2026-12-15 | D-9 | 税務 | 予定納税確認 |\n'
            'https://example.com/verbose-link\n'
            'line 3\nline 4\nline 5\nline 6\nline 7\n'
            '以上です。\n'
        )
        concise = delivery.format_concise_report(verbose)
        self.assertNotIn('|---|', concise)
        self.assertNotIn('## 概要', concise)
        self.assertNotIn('以上です', concise)
        self.assertNotIn('https://example.com/verbose-link', concise)
        self.assertIn('・2026-12-10 / D-4 / 現職 / 年末調整提出', concise)
        self.assertLessEqual(len(concise.splitlines()), 6)

    def test_archive_only_mode_writes_note_without_push_and_prefs_default_alert(self):
        # Missing or unset routine preference defaults to 'alert' (2026-12-13 directive); explicit off/quiet honored.
        missing_prefs = self.root / 'no-prefs.json'
        self.assertEqual(delivery.routine_push_level(missing_prefs), 'alert')
        prefs_file = self.root / 'prefs.json'
        prefs_file.write_text(json.dumps({'kinds': {'all_staff': 'alert'}}), encoding='utf-8')
        self.assertEqual(delivery.routine_push_level(prefs_file), 'alert')
        prefs_file.write_text(json.dumps({'kinds': {'routine': 'off'}}), encoding='utf-8')
        self.assertEqual(delivery.routine_push_level(prefs_file), 'off')
        prefs_file.write_text(json.dumps({'kinds': {'routine': 'quiet'}}), encoding='utf-8')
        self.assertEqual(delivery.routine_push_level(prefs_file), 'quiet')

        # store_report with push_enabled=False still stores card in 定期実行 and tracks failures, with zero push.
        def write_note(body, key):
            self.notes.append(('laa-cto', body, key))
            return 'chat-routines'

        receipt = delivery.store_report(
            {'id': 'job-arch', 'name': 'Daily Audit', 'execution_id': 'run-arch-1'},
            '確認必要: 1件',
            'laa-cto',
            write_note=write_note,
            send=self.sent.append,
            receipt_path=self.root / 'arch.db',
            push_enabled=False,
            fix=self.fix,
            now=lambda: self.clock,
        )
        self.assertEqual(receipt['status'], 'shown')
        self.assertEqual(receipt['notification_status'], 'archive_only')
        self.assertEqual(len(self.notes), 1)
        self.assertEqual(self.sent, [])

    def test_healthy_zero_finding_summary_filtered_and_jst_night_passive_behavior(self):
        # Multi-clause healthy all-clear / zero-error summary is suppressed, while mixed actionable passes.
        self.assertFalse(delivery.is_important_routine_report(
            {'id': 'job-chk', 'name': '変更漏れ確認'}, '点検済み 12件、異常なし、エラー0件。',
        ))
        self.assertTrue(delivery.is_important_routine_report(
            {'id': 'job-chk', 'name': '変更漏れ確認'}, 'エラー0件、新規候補3件を確認しました。',
        ))

        def write_note(body, key):
            self.notes.append(('laa-monet', body, key))
            return 'chat-routines'

        # 2026-12-13 03:00 JST (= 2026-12-12 18:00 UTC) -> night quiet: non-failure alert delivers passively, failure delivers actively.
        import datetime as dt
        night_epoch = dt.datetime(2026, 12, 13, 3, 0, tzinfo=dt.timezone(dt.timedelta(hours=9))).timestamp()
        day_epoch = dt.datetime(2026, 12, 13, 7, 0, tzinfo=dt.timezone(dt.timedelta(hours=9))).timestamp()
        rpath = self.root / 'night-day.db'

        delivery.store_report(
            {'id': 'job-n1', 'name': '更新監視', 'execution_id': 'exec-n1'},
            '更新あり: 2件', 'laa-cto', write_note=write_note, send=self.sent.append,
            receipt_path=rpath, push_enabled=True, push_level='alert', fix=self.fix, now=lambda: night_epoch,
        )
        self.assertEqual(self.sent[-1].get('level'), 'passive')

        delivery.store_report(
            {'id': 'job-n2', 'name': 'セキュリティ点検', 'execution_id': 'exec-n2'},
            '障害: audit_failed', 'laa-cso', write_note=write_note, send=self.sent.append,
            receipt_path=rpath, push_enabled=True, push_level='alert', for_failure=True, fix=self.fix, now=lambda: night_epoch,
        )
        self.assertIsNone(self.sent[-1].get('level'))

        # 07:00 JST Morning Brief -> active daytime alert (not passive).
        delivery.store_report(
            {'id': 'job-d1', 'name': 'Monet｜朝のブリーフ', 'execution_id': 'exec-d1'},
            '本日の予定2件、重要メール1件を確認しました。', 'laa-monet', write_note=write_note, send=self.sent.append,
            receipt_path=rpath, push_enabled=True, push_level='alert', fix=self.fix, now=lambda: day_epoch,
        )
        self.assertIsNone(self.sent[-1].get('level'))

    def test_quiet_push_level_emits_passive_level_while_off_suppresses_push(self):
        def write_note(body, key):
            self.notes.append(('laa-cto', body, key))
            return 'chat-routines'

        receipt_path = self.root / 'quiet-level.db'
        job_q = {'id': 'job-quiet', 'name': '静穏テスト', 'execution_id': 'exec-q1'}
        receipt_q = delivery.store_report(
            job_q, '更新あり: 1件確認しました。', 'laa-cto',
            write_note=write_note, send=self.sent.append, receipt_path=receipt_path,
            push_enabled=True, push_level='quiet', fix=self.fix, now=lambda: self.clock,
        )
        self.assertEqual(receipt_q['notification_status'], 'accepted')
        self.assertEqual(len(self.sent), 1)
        self.assertEqual(self.sent[0].get('level'), 'passive')

        job_off = {'id': 'job-off', 'name': 'オフテスト', 'execution_id': 'exec-o1'}
        receipt_off = delivery.store_report(
            job_off, '更新あり: 1件確認しました。', 'laa-cto',
            write_note=write_note, send=self.sent.append, receipt_path=receipt_path,
            push_enabled=True, push_level='off', fix=self.fix, now=lambda: self.clock,
        )
        self.assertEqual(receipt_off['notification_status'], 'archive_only')
        self.assertEqual(len(self.sent), 1)

    def test_deliverable_video_and_hp_links_pass_importance_and_are_preserved(self):
        raw_video = (
            'PR動画が完成しました。\n'
            'https://drive.google.com/file/d/1cr1z44jWQ54OrTM5M5v0PMZ2LkIaYcWl/view?usp=sharing\n'
        )
        self.assertTrue(delivery.is_important_routine_report({'id': 'job-vid', 'name': '動画確認'}, raw_video))
        concise_video = delivery.format_concise_report(raw_video)
        self.assertIn('hortensia://drive?account=workspace&id=1cr1z44jWQ54OrTM5M5v0PMZ2LkIaYcWl&kind=file', concise_video)

        raw_hp = (
            'HP更新を公開しました。\n'
            'https://www.laa-inc.com/works\n'
        )
        self.assertTrue(delivery.is_important_routine_report({'id': 'job-hp', 'name': 'HP確認'}, raw_hp))
        concise_hp = delivery.format_concise_report(raw_hp)
        self.assertIn('https://www.laa-inc.com/works', concise_hp)

    def test_headline_included_and_relay_refusal_boilerplate_suppressed(self):
        refusal = (
            '社長、この予約送信で実行できるのはアプリ内での返信までです。'
            '新たな並列調査の起動、ローカル資料の参照、別送信は行っていません。'
        )
        self.assertFalse(delivery.is_important_routine_report({'id': 'work-fa219fe7', 'name': 'Dots公開リサーチ'}, refusal))
        self.assertTrue(delivery.is_important_routine_report({'id': 'work-fa219fe7', 'name': 'Dots公開リサーチ'}, refusal, for_failure=True))

        receipt = self.report(run='run-headline', text='更新あり: Chrome 160', profile='laa-cto', job='u5a7e')
        self.assertEqual(receipt['status'], 'shown')
        self.assertEqual(self.sent[-1]['headline'], 'Daily')
        self.assertEqual(self.sent[-1]['title'], 'Ada · Daily')

    def test_transient_push_retry_and_enqueue_fallback(self):
        class FakeRelayRejected(Exception):
            def __init__(self, status):
                super().__init__(f'HTTP {status}')
                self.status = status

        # Succeeds on retry after transient 502.
        attempts = []
        sleeps = []

        class FlakyClient:
            RelayRejected = FakeRelayRejected

            @staticmethod
            def send_now(payload):
                attempts.append(payload)
                if len(attempts) < 2:
                    raise FakeRelayRejected(502)

            @staticmethod
            def enqueue(payload):
                raise AssertionError('should not enqueue when retry succeeds')

        self.assertTrue(delivery._deliver_push_with_retry(FlakyClient, {'event_id': 'e1'}, max_attempts=3, sleep=sleeps.append))
        self.assertEqual(len(attempts), 2)
        self.assertEqual(sleeps, [1.5])

        # Falls back to enqueue when all transient retries fail.
        queued = []

        class DownClient:
            RelayRejected = FakeRelayRejected

            @staticmethod
            def send_now(payload):
                raise FakeRelayRejected(502)

            @staticmethod
            def enqueue(payload):
                queued.append(payload)
                return True

        self.assertTrue(delivery._deliver_push_with_retry(DownClient, {'event_id': 'e2'}, max_attempts=2, sleep=lambda _: None))
        self.assertEqual(queued, [{'event_id': 'e2'}])

        # Hard 401 auth error raises immediately without retry.
        class AuthFailClient:
            RelayRejected = FakeRelayRejected

            @staticmethod
            def send_now(payload):
                raise FakeRelayRejected(401)

        with self.assertRaises(FakeRelayRejected):
            delivery._deliver_push_with_retry(AuthFailClient, {'event_id': 'e3'}, max_attempts=3, sleep=lambda _: None)

    def test_send_routines_group_push_respects_prefs_quiet_hours_and_release_archive(self):
        import datetime as dt

        day_epoch = dt.datetime(2026, 12, 15, 13, 0, tzinfo=dt.timezone(dt.timedelta(hours=9))).timestamp()
        night_epoch = dt.datetime(2026, 12, 15, 2, 0, tzinfo=dt.timezone(dt.timedelta(hours=9))).timestamp()
        prefs = self.root / 'prefs.json'
        prefs.write_text(json.dumps({'kinds': {'routine': 'alert'}}), encoding='utf-8')
        pushed = []

        # Release confirmation card is archive-only (no push).
        rel = delivery.send_routines_group_push(
            '配信確認', 'HortensiaのTestFlight版を確認しました。',
            key='release:hortensia:1', speaker='laa-cto', session_id='routines-chat',
            prefs_path=prefs, now=lambda: day_epoch, send=pushed.append,
        )
        self.assertEqual(rel['reason'], 'release_archive_only')
        self.assertEqual(pushed, [])

        # Actionable daytime routines note pushes with headline + active level.
        res = delivery.send_routines_group_push(
            'Monet｜社長タスク', '確認必要: 期限超過タスク2件あり。',
            key='task-proposals:2026-12-15', speaker='laa-monet', session_id='routines-chat',
            prefs_path=prefs, now=lambda: day_epoch, send=pushed.append,
        )
        self.assertEqual(res['status'], 'accepted')
        self.assertEqual(res['level'], 'alert')
        self.assertEqual(pushed[-1]['headline'], '社長タスク')
        self.assertEqual(pushed[-1]['session_id'], 'routines-chat')
        self.assertNotIn('level', pushed[-1])

        # Nighttime non-failure pushes passively; failure pushes actively.
        res_night = delivery.send_routines_group_push(
            'Ada｜容量監視', '空き容量が低下しています。',
            key='storage:1', speaker='laa-cto', session_id='routines-chat',
            prefs_path=prefs, now=lambda: night_epoch, send=pushed.append,
        )
        self.assertEqual(res_night['level'], 'passive')
        self.assertEqual(pushed[-1]['level'], 'passive')

        res_fail = delivery.send_routines_group_push(
            'Ada｜障害監視', '障害: disk_full',
            key='storage:2', speaker='laa-cto', session_id='routines-chat',
            for_failure=True, prefs_path=prefs, now=lambda: night_epoch, send=pushed.append,
        )
        self.assertEqual(res_fail['level'], 'alert')
        self.assertNotIn('level', pushed[-1])

        # Explicit off preference skips push.
        prefs.write_text(json.dumps({'kinds': {'routine': 'off'}}), encoding='utf-8')
        res_off = delivery.send_routines_group_push(
            'Monet｜社長タスク', '確認必要: 1件',
            key='task-proposals:off', speaker='laa-monet', session_id='routines-chat',
            prefs_path=prefs, now=lambda: day_epoch, send=pushed.append,
        )
        self.assertEqual(res_off['reason'], 'archive_only')

    def test_send_routines_group_push_dedupes_via_receipt_db(self):
        import datetime as dt

        day_epoch = dt.datetime(2026, 12, 15, 13, 0, tzinfo=dt.timezone(dt.timedelta(hours=9))).timestamp()
        prefs = self.root / 'prefs.json'
        prefs.write_text(json.dumps({'kinds': {'routine': 'alert'}}), encoding='utf-8')
        receipt = self.root / 'routine-notifications.db'
        pushed = []

        first = delivery.send_routines_group_push(
            'Monet｜社長タスク', '確認必要: 重複送信しないこと。',
            key='task-proposals:dedupe-1', speaker='laa-monet', session_id='routines-chat',
            prefs_path=prefs, receipt_path=receipt, now=lambda: day_epoch, send=pushed.append,
        )
        second = delivery.send_routines_group_push(
            'Monet｜社長タスク', '確認必要: 重複送信しないこと。',
            key='task-proposals:dedupe-1', speaker='laa-monet', session_id='routines-chat',
            prefs_path=prefs, receipt_path=receipt, now=lambda: day_epoch, send=pushed.append,
        )
        self.assertEqual(first['status'], 'accepted')
        self.assertEqual(second['status'], 'skipped')
        self.assertEqual(second['reason'], 'duplicate')
        self.assertEqual(len(pushed), 1)


if __name__ == '__main__':
    unittest.main()
