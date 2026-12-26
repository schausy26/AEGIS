import sqlite3
import contextlib
import io
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch, Mock

from bridge import (Gate, LedgerValidationError, ListenerBusy, PING, SchemaMismatch, admit, diagnose_reply, diagnose_target, diagnose_startup, initial_cursor, main,
                    listener_lock, normalize_sender, open_ledger, poll, run_listener, safe_error,
                    send_fixed_reply, validate_schema)

ALLOWED = '+16125550123'  # Synthetic only; not the user's address.
OTHER = '+16125550124'


def database():
    db = sqlite3.connect(':memory:')
    db.executescript('''
      CREATE TABLE message (guid TEXT, handle_id INTEGER, service TEXT, is_from_me INTEGER, text TEXT);
      CREATE TABLE handle (id TEXT);
      CREATE TABLE chat (chat_identifier TEXT);
      CREATE TABLE chat_message_join (message_id INTEGER, chat_id INTEGER);
      CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER);
      INSERT INTO handle VALUES ('+16125550123'), ('+16125550124');
      INSERT INTO chat VALUES ('+16125550123'), ('+16125550124'), ('group');
      INSERT INTO chat_handle_join VALUES (1,1), (2,2), (3,1), (3,2);
    ''')
    return db


def add(db, guid='g1', sender=1, chat=1, text=PING, service='iMessage', from_me=0):
    rowid = db.execute('INSERT INTO message VALUES (?,?,?,?,?)',
                       (guid, sender, service, from_me, text)).lastrowid
    db.execute('INSERT INTO chat_message_join VALUES (?,?)', (rowid, chat))
    return rowid


class BridgeTests(unittest.TestCase):
    def test_listener_lock_rejects_second_instance_and_releases(self):
        with tempfile.TemporaryDirectory() as temp:
            home = Path(temp)
            folder = home / 'Library' / 'AEGIS Ping Bridge'
            folder.mkdir(parents=True, mode=0o700)
            with listener_lock(home):
                with self.assertRaises(ListenerBusy):
                    with listener_lock(home):
                        pass
            with listener_lock(home):
                pass

    def test_gate_cache_is_bounded_and_does_not_stop_long_running_listener(self):
        gate = Gate(ALLOWED)
        for i in range(1100):
            self.assertTrue(gate.accept(f'id-{i}', ALLOWED, 'iMessage', 0, 1, 1, ALLOWED, PING))
        self.assertLessEqual(len(gate.seen), 1024)

    def test_multiple_messages_and_duplicate_admission(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / 'synthetic.sqlite3'
            source = database(); db = sqlite3.connect(path); source.backup(db); source.close()
            ledger = sqlite3.connect(':memory:', isolation_level=None)
            ledger.execute('CREATE TABLE consumed (digest BLOB PRIMARY KEY)')
            class Stop:
                stopped = False
                def is_set(self): return self.stopped
                def wait(self, _delay): return self.stopped
            stop = Stop()
            events = iter([(1, 'id-one'), (2, 'id-one'), (3, 'id-two')])
            def next_poll(_db, _gate, cursor):
                try: return next(events)
                except StopIteration:
                    stop.stopped = True
                    return cursor, None
            with patch('bridge.initial_cursor', side_effect=[0, 100, 100, 100, 100]), \
                 patch('bridge.poll', side_effect=next_poll), patch('bridge.send_fixed_reply') as send, \
                 contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(run_listener(db, ledger, ALLOWED, path, stop), 0)
            self.assertEqual(send.call_count, 2)
            self.assertEqual(ledger.execute('SELECT COUNT(*) FROM consumed').fetchone()[0], 2)
            db.close(); ledger.close()

    def test_real_poll_loop_ignores_history_and_processes_multiple_new_messages(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / 'synthetic.sqlite3'
            source = database(); add(source, 'historical'); source.commit()
            db = sqlite3.connect(path); source.backup(db); source.close()
            writer = sqlite3.connect(path)
            ledger = sqlite3.connect(':memory:', isolation_level=None)
            ledger.execute('CREATE TABLE consumed (digest BLOB PRIMARY KEY)')
            class Stop:
                stopped = False
                populated = False
                def is_set(self): return self.stopped
                def wait(self, delay):
                    if delay == 2.0 and not self.populated:
                        self.populated = True
                        add(writer, 'first'); add(writer, 'first'); add(writer, 'second')
                        writer.commit()
                    return self.stopped
            stop = Stop()
            def sent(_sender):
                if ledger.execute('SELECT COUNT(*) FROM consumed').fetchone()[0] == 2:
                    stop.stopped = True
            with patch('bridge.send_fixed_reply', side_effect=sent) as send, contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(run_listener(db, ledger, ALLOWED, path, stop), 0)
            self.assertEqual(send.call_count, 2)
            self.assertEqual(ledger.execute('SELECT COUNT(*) FROM consumed').fetchone()[0], 2)
            self.assertTrue(admit(ledger, 'historical'))
            db.close(); writer.close(); ledger.close()

    def test_uncertain_send_is_never_retried_and_listener_can_continue(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / 'synthetic.sqlite3'
            source = database(); db = sqlite3.connect(path); source.backup(db); source.close()
            ledger = sqlite3.connect(':memory:', isolation_level=None)
            ledger.execute('CREATE TABLE consumed (digest BLOB PRIMARY KEY)')
            class Stop:
                stopped = False
                def is_set(self): return self.stopped
                def wait(self, _delay): return self.stopped
            stop = Stop(); events = iter([(1, 'id-one'), (2, 'id-one'), (3, 'id-two')])
            def next_poll(_db, _gate, cursor):
                try: return next(events)
                except StopIteration:
                    stop.stopped = True
                    return cursor, None
            with patch('bridge.initial_cursor', side_effect=[0, 100, 100, 100, 100]), \
                 patch('bridge.poll', side_effect=next_poll), \
                 patch('bridge.send_fixed_reply', side_effect=[subprocess.TimeoutExpired('hidden', 15), None]) as send, \
                 contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(run_listener(db, ledger, ALLOWED, path, stop), 0)
            self.assertEqual(send.call_count, 2)
            self.assertFalse(admit(ledger, 'id-one'))
            db.close(); ledger.close()

    def test_replaced_database_stops_before_poll_or_send(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / 'synthetic.sqlite3'
            source = database(); db = sqlite3.connect(path); source.backup(db); source.close()
            ledger = sqlite3.connect(':memory:', isolation_level=None)
            with patch('bridge.database_identity', side_effect=[(1, 2), (1, 3)]), \
                 patch('bridge.poll') as poll_mock, patch('bridge.send_fixed_reply') as send, \
                 contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(run_listener(db, ledger, ALLOWED, path), 2)
            poll_mock.assert_not_called(); send.assert_not_called()
            db.close(); ledger.close()

    def test_database_recovery_is_bounded(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / 'synthetic.sqlite3'
            source = database(); db = sqlite3.connect(path); source.backup(db); source.close()
            ledger = sqlite3.connect(':memory:', isolation_level=None)
            class Stop:
                def is_set(self): return False
                def wait(self, _delay): return False
            with patch('bridge.poll', side_effect=sqlite3.OperationalError('private')), \
                 patch('bridge.open_messages_db', side_effect=sqlite3.OperationalError('private')) as reopen, \
                 patch('bridge.send_fixed_reply') as send, contextlib.redirect_stdout(io.StringIO()), \
                 contextlib.redirect_stderr(io.StringIO()) as err:
                self.assertEqual(run_listener(db, ledger, ALLOWED, path, Stop()), 2)
            self.assertEqual(reopen.call_count, 5)
            self.assertNotIn('private', err.getvalue()); send.assert_not_called()
            ledger.close()

    def test_transient_database_error_recovers_without_rebaselining(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / 'synthetic.sqlite3'
            source = database(); db = sqlite3.connect(path); source.backup(db); source.close()
            ledger = sqlite3.connect(':memory:', isolation_level=None)
            ledger.execute('CREATE TABLE consumed (digest BLOB PRIMARY KEY)')
            class Stop:
                stopped = False
                def is_set(self): return self.stopped
                def wait(self, _delay): return self.stopped
            stop = Stop(); seen_cursors = []
            def next_poll(_db, _gate, cursor):
                seen_cursors.append(cursor)
                if len(seen_cursors) == 1:
                    raise sqlite3.OperationalError('temporary')
                stop.stopped = True
                return cursor, None
            out = io.StringIO()
            with patch('bridge.poll', side_effect=next_poll), contextlib.redirect_stdout(out):
                self.assertEqual(run_listener(db, ledger, ALLOWED, path, stop), 0)
            self.assertEqual(seen_cursors, [0, 0])
            self.assertIn('access restored', out.getvalue())
            ledger.close()

    def test_simulated_ten_minute_idle_has_no_actions(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / 'synthetic.sqlite3'
            source = database(); db = sqlite3.connect(path); source.backup(db); source.close()
            ledger = sqlite3.connect(':memory:', isolation_level=None)
            class Stop:
                cycles = 0
                def is_set(self): return self.cycles >= 300
                def wait(self, delay):
                    if delay == 2.0:
                        self.cycles += 1
                    return self.is_set()
            stop = Stop()
            with patch('bridge.send_fixed_reply') as send, contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(run_listener(db, ledger, ALLOWED, path, stop), 0)
            self.assertEqual(stop.cycles, 300)
            send.assert_not_called()
            db.close(); ledger.close()
    def test_sender_syntax(self):
        self.assertEqual(normalize_sender('User@Example.COM'), 'user@example.com')
        self.assertEqual(normalize_sender(ALLOWED), ALLOWED)
        for value in ['', '  '+ALLOWED, '6125550123', 'user@example.com\n', 'a@b', 'é@example.com']:
            with self.subTest(value=value), self.assertRaises(ValueError):
                normalize_sender(value)

    def test_history_excluded_and_new_ping_accepted(self):
        db = database(); add(db, 'old'); cursor = initial_cursor(db)
        cursor, result = poll(db, Gate(ALLOWED), cursor)
        self.assertFalse(result)
        add(db, 'new'); cursor, result = poll(db, Gate(ALLOWED), cursor)
        self.assertTrue(result)
        # Restart baseline means previously processed rows cannot replay.
        self.assertFalse(poll(db, Gate(ALLOWED), initial_cursor(db))[1])

    def test_unknown_sms_outgoing_and_group_denied(self):
        for kwargs in [dict(sender=2, chat=2), dict(service='SMS'),
                       dict(from_me=1), dict(chat=3), dict(sender=1, chat=2)]:
            with self.subTest(kwargs=kwargs):
                db = database(); cursor = initial_cursor(db); add(db, **kwargs)
                self.assertFalse(poll(db, Gate(ALLOWED), cursor)[1])

    def test_exact_content_and_missing_fields(self):
        for value in ['AEGIS PING ', 'aegis ping', 'AEGIS PING\n', '', None, b'AEGIS PING',
                      'run shell command', 'open an application', 'use AI to control my desktop',
                      'AEGIS PING; run shell command']:
            with self.subTest(value=value):
                db = database(); cursor = initial_cursor(db); add(db, text=value)
                self.assertFalse(poll(db, Gate(ALLOWED), cursor)[1])

    def test_guid_replay_and_malformed_metadata(self):
        gate = Gate(ALLOWED)
        fields = ('id1', ALLOWED, 'iMessage', 0, 1, 1, ALLOWED, PING)
        self.assertTrue(gate.accept(*fields))
        self.assertFalse(gate.accept(*fields))
        for guid in ['', None, 'ü', 'x'*257]:
            self.assertFalse(gate.accept(guid, *fields[1:]))
        for i, replacement in [(2,'SMS'), (3,True), (4,2), (5,2), (6,OTHER)]:
            item = list(fields); item[0] = f'id{i}'; item[i] = replacement
            self.assertFalse(gate.accept(*item))

    def test_ambiguous_and_missing_schema_fail_closed(self):
        db = database(); cursor = initial_cursor(db)
        msg = add(db); db.execute('INSERT INTO chat_message_join VALUES (?,?)', (msg, 2))
        self.assertFalse(poll(db, Gate(ALLOWED), cursor)[1])
        db.execute('DROP TABLE chat_handle_join')
        with self.assertRaises(sqlite3.Error):
            poll(db, Gate(ALLOWED), cursor)

    def test_schema_metadata_is_checked_without_reading_messages(self):
        db = database()
        validate_schema(db)
        db.execute('DROP TABLE chat_handle_join')
        with self.assertRaises(SchemaMismatch):
            validate_schema(db)

    def test_schema_failure_stops_before_boundary_and_reply(self):
        db = sqlite3.connect(':memory:')
        stderr = io.StringIO()
        with patch('bridge.initial_cursor') as cursor, patch('bridge.send_fixed_reply') as send, contextlib.redirect_stderr(stderr):
            self.assertEqual(run_listener(db, sqlite3.connect(':memory:'), ALLOWED), 2)
        cursor.assert_not_called(); send.assert_not_called()
        self.assertIn('schema is incompatible', stderr.getvalue())

    def test_safe_diagnostics_never_echo_exception_text(self):
        secret = 'private message and /sensitive/path'
        for stage, error, expected in [
            ('replay ledger initialization', PermissionError(secret), 'access denied'),
            ('replay ledger initialization', sqlite3.OperationalError(secret), 'SQLite operation failed'),
            ('read-only Messages database open', FileNotFoundError(secret), 'not found'),
            ('read-only Messages database open', sqlite3.OperationalError(secret), 'SQLite could not open'),
            ('Messages schema validation', SchemaMismatch(secret), 'schema is incompatible'),
            ('Messages startup boundary', sqlite3.DatabaseError(secret), 'SQLite operation failed'),
        ]:
            with self.subTest(stage=stage):
                message = safe_error(stage, error)
                self.assertIn(expected, message)
                self.assertNotIn(secret, message)

    def test_ledger_safety_failures_are_specific_and_read_only(self):
        with tempfile.TemporaryDirectory() as temp:
            home = Path(temp)
            parent = home / 'Library'
            parent.mkdir(parents=True)
            folder = parent / 'AEGIS Ping Bridge'
            with self.assertRaises(LedgerValidationError) as failure:
                open_ledger(home, inspect_only=True)
            self.assertEqual(failure.exception.code, 'folder_missing')
            self.assertFalse(folder.exists())
            folder.mkdir(mode=0o700)
            folder.chmod(0o755)
            with self.assertRaises(LedgerValidationError) as failure:
                open_ledger(home, inspect_only=True)
            self.assertEqual(failure.exception.code, 'folder_mode')
            self.assertEqual(os.stat(folder).st_mode & 0o777, 0o755)
            folder.chmod(0o700)
            with self.assertRaises(LedgerValidationError) as failure:
                open_ledger(home, inspect_only=True)
            self.assertEqual(failure.exception.code, 'file_missing')
            self.assertFalse((folder / 'replay.sqlite3').exists())
            db = open_ledger(home); db.close()
            path = folder / 'replay.sqlite3'
            before = path.read_bytes()
            db = open_ledger(home, inspect_only=True); db.close()
            self.assertEqual(path.read_bytes(), before)
            path.chmod(0o644)
            with self.assertRaises(LedgerValidationError) as failure:
                open_ledger(home, inspect_only=True)
            self.assertEqual(failure.exception.code, 'file_mode')
            self.assertEqual(os.stat(path).st_mode & 0o777, 0o644)

    def test_ledger_symlink_is_explicitly_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            home = Path(temp)
            folder = home / 'Library' / 'AEGIS Ping Bridge'
            folder.mkdir(parents=True, mode=0o700)
            target = home / 'elsewhere'; target.touch()
            (folder / 'replay.sqlite3').symlink_to(target)
            with self.assertRaises(LedgerValidationError) as failure:
                open_ledger(home, inspect_only=True)
            self.assertEqual(failure.exception.code, 'file_symlink')

    def test_main_distinguishes_ledger_and_database_failures(self):
        account = SimpleNamespace(pw_name='AEGISaegis', pw_dir='/synthetic')
        for fail_ledger, expected in [(True, 'replay ledger initialization'),
                                      (False, 'read-only Messages database open')]:
            stderr = io.StringIO()
            ledger = Mock()
            with self.subTest(stage=expected), patch('bridge.pwd.getpwuid', return_value=account), \
                 patch('bridge.os.geteuid', return_value=502), patch('builtins.input', return_value=ALLOWED), \
                 patch('bridge.open_ledger', side_effect=PermissionError('secret') if fail_ledger else None, return_value=ledger), \
                 patch('bridge.listener_lock', return_value=contextlib.nullcontext()), \
                 patch('bridge.database_identity', return_value=(1, 2)), \
                 patch('bridge.open_messages_db', side_effect=sqlite3.OperationalError('secret')) as open_db, \
                 patch('bridge.send_fixed_reply') as send, contextlib.redirect_stderr(stderr):
                self.assertEqual(main([]), 2)
            self.assertIn(expected, stderr.getvalue())
            self.assertNotIn('secret', stderr.getvalue())
            send.assert_not_called()
            if fail_ledger:
                open_db.assert_not_called()
            else:
                ledger.close.assert_called_once()

    def test_diagnostics_do_not_process_or_send_messages(self):
        db = database(); add(db, 'historical')
        stdout = io.StringIO()
        with patch('bridge.poll') as poll_mock, patch('bridge.send_fixed_reply') as send, contextlib.redirect_stdout(stdout):
            self.assertEqual(diagnose_startup(db), 0)
        poll_mock.assert_not_called(); send.assert_not_called()
        self.assertIn('no messages were processed or sent', stdout.getvalue())

    def test_diagnostic_mode_does_not_request_sender(self):
        account = SimpleNamespace(pw_name='AEGISaegis', pw_dir='/synthetic')
        ledger = Mock()
        with patch('bridge.pwd.getpwuid', return_value=account), patch('bridge.os.geteuid', return_value=502), \
             patch('builtins.input') as sender_input, patch('bridge.open_ledger', return_value=ledger), \
             patch('bridge.open_messages_db', side_effect=PermissionError('private')), \
             contextlib.redirect_stderr(io.StringIO()), contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(main(['--diagnose']), 2)
        sender_input.assert_not_called()

    def test_initialize_diagnostics_can_initialize_only_approved_ledger(self):
        account = SimpleNamespace(pw_name='AEGISaegis', pw_dir='/synthetic')
        ledger = Mock()
        with patch('bridge.pwd.getpwuid', return_value=account), patch('bridge.os.geteuid', return_value=502), \
             patch('builtins.input') as sender_input, patch('bridge.open_ledger', return_value=ledger) as open_mock, \
             patch('bridge.open_messages_db', side_effect=PermissionError('private')), \
             patch('bridge.send_fixed_reply') as send, \
             contextlib.redirect_stderr(io.StringIO()), contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(main(['--initialize-diagnose']), 2)
        self.assertEqual(open_mock.call_args.kwargs['inspect_only'], False)
        sender_input.assert_not_called(); send.assert_not_called()

    @patch('bridge.subprocess.run')
    def test_reply_diagnostic_uses_fixed_no_send_checks(self, run):
        run.return_value.returncode = 0
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(diagnose_reply(), 0)
        self.assertEqual(run.call_count, 3)
        for call in run.call_args_list:
            command = call.args[0]
            self.assertEqual(command[:2], ['/usr/bin/osascript', '-e'])
            self.assertNotIn('send', command[2].lower())
            self.assertEqual(call.kwargs['timeout'], 15)
            self.assertEqual(call.kwargs['stdout'], subprocess.DEVNULL)
            self.assertEqual(call.kwargs['stderr'], subprocess.DEVNULL)

    @patch('bridge.subprocess.run')
    def test_reply_diagnostic_timeout_fails_closed_without_echo(self, run):
        run.side_effect = subprocess.TimeoutExpired('private message', 15)
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            self.assertEqual(diagnose_reply(), 2)
        self.assertEqual(run.call_count, 1)
        self.assertIn('timed out', output.getvalue())
        self.assertNotIn('private message', output.getvalue())

    def test_reply_diagnostic_does_not_open_data_or_request_sender(self):
        account = SimpleNamespace(pw_name='AEGISaegis', pw_dir='/synthetic')
        with patch('bridge.pwd.getpwuid', return_value=account), patch('bridge.os.geteuid', return_value=502), \
             patch('builtins.input') as sender_input, patch('bridge.open_ledger') as ledger, \
             patch('bridge.open_messages_db') as database, patch('bridge.send_fixed_reply') as send, \
             patch('bridge.diagnose_reply', return_value=0):
            self.assertEqual(main(['--diagnose-reply']), 0)
        sender_input.assert_not_called(); ledger.assert_not_called()
        database.assert_not_called(); send.assert_not_called()

    @patch('bridge.subprocess.run')
    def test_target_diagnostic_checks_only_fixed_scripts_without_send(self, run):
        run.return_value.returncode = 0
        run.return_value.stdout = b'ONE_MATCH\n'
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(diagnose_target(ALLOWED), 0)
        self.assertEqual(run.call_count, 3)
        for call in run.call_args_list:
            command = call.args[0]
            self.assertEqual(command[:2], ['/usr/bin/osascript', '-e'])
            self.assertNotIn('send ', command[2].lower())
            self.assertEqual(command[3], ALLOWED)
            self.assertEqual(call.kwargs['timeout'], 15)
            self.assertEqual(call.kwargs['stdout'], subprocess.PIPE)
            self.assertEqual(call.kwargs['stderr'], subprocess.DEVNULL)

    @patch('bridge.subprocess.run')
    def test_target_diagnostic_stops_when_account_lookup_times_out(self, run):
        run.side_effect = subprocess.TimeoutExpired('private', 15)
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            self.assertEqual(diagnose_target(ALLOWED), 2)
        self.assertEqual(run.call_count, 1)
        self.assertIn('Connected iMessage account selection: timed out', output.getvalue())
        self.assertNotIn('private', output.getvalue())

    @patch('bridge.subprocess.run')
    def test_target_diagnostic_reports_only_known_statuses(self, run):
        for value, expected in [(b'NO_PARTICIPANT\n', 'no participant matched'),
                                (b'MULTIPLE_PARTICIPANTS\n', 'more than one participant'),
                                (b'AUTOMATION_DENIED\n', 'Automation access was denied'),
                                (b'OBJECT_NOT_FOUND\n', 'object could not be found'),
                                (b'ERROR_-10006\n', 'error number -10006'),
                                (b'ERROR_1234567890123\n', 'unrecognized result was suppressed'),
                                (b'PRIVATE CONTENT\n', 'unrecognized result was suppressed')]:
            with self.subTest(value=value):
                run.reset_mock()
                run.side_effect = [SimpleNamespace(returncode=0, stdout=b'ONE_MATCH\n'),
                                   SimpleNamespace(returncode=0, stdout=value),
                                   SimpleNamespace(returncode=0, stdout=b'ONE_MATCH\n')]
                output = io.StringIO()
                with contextlib.redirect_stdout(output):
                    self.assertEqual(diagnose_target(ALLOWED), 2)
                self.assertEqual(run.call_count, 3)
                self.assertIn(expected, output.getvalue())
                self.assertNotIn('PRIVATE CONTENT', output.getvalue())

    def test_target_diagnostic_does_not_open_ledger_or_messages_database(self):
        account = SimpleNamespace(pw_name='AEGISaegis', pw_dir='/synthetic')
        with patch('bridge.pwd.getpwuid', return_value=account), patch('bridge.os.geteuid', return_value=502), \
             patch('builtins.input', return_value=ALLOWED), patch('bridge.open_ledger') as ledger, \
             patch('bridge.open_messages_db') as db, patch('bridge.send_fixed_reply') as send, \
             patch('bridge.diagnose_target', return_value=0) as target:
            self.assertEqual(main(['--diagnose-target']), 0)
        target.assert_called_once_with(ALLOWED)
        ledger.assert_not_called(); db.assert_not_called(); send.assert_not_called()

    def test_durable_admission_and_write_failure(self):
        db = sqlite3.connect(':memory:', isolation_level=None)
        db.execute('CREATE TABLE consumed (digest BLOB PRIMARY KEY)')
        self.assertTrue(admit(db, 'message-id'))
        self.assertFalse(admit(db, 'message-id'))
        self.assertNotIn('message-id', repr(db.execute('SELECT * FROM consumed').fetchall()))
        db.execute('DROP TABLE consumed')
        with self.assertRaises(sqlite3.Error):
            admit(db, 'different-id')
        self.assertFalse(db.in_transaction)

    def test_replay_rejected_after_reopening_ledger(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'synthetic.sqlite3'
            db = sqlite3.connect(path, isolation_level=None)
            db.execute('CREATE TABLE consumed (digest BLOB PRIMARY KEY)')
            self.assertTrue(admit(db, 'synthetic-id')); db.close()
            db = sqlite3.connect(path, isolation_level=None)
            self.assertFalse(admit(db, 'synthetic-id')); db.close()

    @patch('bridge.subprocess.run')
    def test_reply_uses_fixed_script_no_shell(self, run):
        run.return_value.returncode = 0
        send_fixed_reply(ALLOWED)
        args, kwargs = run.call_args
        self.assertEqual(args[0][0], '/usr/bin/osascript')
        self.assertTrue(args[0][1].endswith('/reply.applescript'))
        self.assertEqual(args[0][2], ALLOWED)
        self.assertNotIn('shell', kwargs)
        self.assertEqual(kwargs['timeout'], 15)

    def test_reply_script_confines_recipient_and_fixed_message(self):
        script = Path(__file__).with_name('reply.applescript').read_text(encoding='utf-8')
        account_check = script.index('if (count of availableAccounts) is not 1')
        id_lookup = script.index('participant id (accountID & ":" & allowedHandle)')
        handle_check = script.index('if (handle of selectedParticipant) is not allowedHandle')
        send = script.index('send "AEGIS ONLINE" to selectedParticipant')
        self.assertLess(account_check, id_lookup)
        self.assertLess(id_lookup, handle_check)
        self.assertLess(handle_check, send)
        self.assertEqual(script.count('send "'), 1)

if __name__ == '__main__':
    unittest.main()
