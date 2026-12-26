#!/usr/bin/env python3
"""Isolated iMessage ping listener. Never connected to desktop control."""
from __future__ import annotations

import hashlib
import contextlib
import fcntl
import os
import pwd
import re
import signal
import sqlite3
import stat
import subprocess
import sys
import threading
import time
from pathlib import Path
from urllib.parse import quote

PING = 'AEGIS PING'
REPLY = 'AEGIS ONLINE'
MAX_BATCH = 64
MAX_SEEN = 1024
MAX_LEDGER_ENTRIES = 100_000
POLL_SECONDS = 2.0
MAX_DB_RETRIES = 5
MIN_REPLY_INTERVAL = 5.0

# Fixed metadata only; these names are not supplied by messages or the model.
REQUIRED_SCHEMA = {
    'message': {'guid', 'handle_id', 'service', 'is_from_me', 'text'},
    'handle': {'id'},
    'chat': {'chat_identifier'},
    'chat_message_join': {'message_id', 'chat_id'},
    'chat_handle_join': {'chat_id', 'handle_id'},
}


class SchemaMismatch(Exception):
    pass


class ListenerBusy(Exception):
    pass


class LedgerValidationError(Exception):
    # Only fixed, non-sensitive descriptions may be displayed.
    MESSAGES = {
        'parent_type': 'The AEGIS Library is not a regular directory (or is a symbolic link).',
        'parent_owner': 'The AEGIS Library is not owned by the AEGIS account.',
        'folder_missing': 'The AEGIS replay-ledger directory does not exist.',
        'folder_type': 'The AEGIS replay-ledger directory is not a directory (or is a symbolic link).',
        'folder_owner': 'The AEGIS replay-ledger directory is not owned by the AEGIS account.',
        'folder_mode': 'The AEGIS replay-ledger directory permissions are not exactly 0700.',
        'file_missing': 'The AEGIS replay-ledger file does not exist.',
        'file_type': 'The AEGIS replay-ledger file is not a regular file.',
        'file_owner': 'The AEGIS replay-ledger file is not owned by the AEGIS account.',
        'file_mode': 'The AEGIS replay-ledger file permissions are not exactly 0600.',
        'file_links': 'The AEGIS replay-ledger file has more than one hard link.',
        'file_symlink': 'The AEGIS replay-ledger file is a symbolic link.',
        'table_missing': 'The AEGIS replay ledger does not contain its expected table.',
    }

    def __init__(self, code: str):
        if code not in self.MESSAGES:
            raise ValueError('Unknown diagnostic code')
        self.code = code


def validate_schema(db: sqlite3.Connection) -> None:
    for table, required in REQUIRED_SCHEMA.items():
        # Table is a fixed constant from REQUIRED_SCHEMA, not outside input.
        columns = {row[1] for row in db.execute(f'PRAGMA table_info("{table}")')}
        if not required.issubset(columns):
            raise SchemaMismatch()


def safe_error(stage: str, error: Exception) -> str:
    """Never print exception text, paths, SQL values, message content or sender."""
    if isinstance(error, SchemaMismatch):
        return 'Messages schema is incompatible with this prototype; no messages were processed.'
    if isinstance(error, LedgerValidationError):
        return stage + ': ' + LedgerValidationError.MESSAGES[error.code] + ' No changes were made to fix this.'
    if isinstance(error, ListenerBusy):
        return 'Another AEGIS ping listener is already running; no second listener was started.'
    if isinstance(error, DatabaseChanged):
        return 'Messages database identity changed; listener stopped safely.'
    if isinstance(error, PermissionError):
        return stage + ': access denied by the operating system; the responsible permission is not yet confirmed.'
    if isinstance(error, FileNotFoundError):
        return stage + ': a required file or directory was not found.'
    if isinstance(error, sqlite3.Error):
        code = getattr(error, 'sqlite_errorcode', None)
        suffix = f' (SQLite code {code})' if type(code) is int and 0 <= code <= 65535 else ''
        if stage == 'read-only Messages database open':
            return stage + ': SQLite could not open or initialize the database' + suffix + '; the cause may be access, storage, or database state.'
        return stage + ': a SQLite operation failed' + suffix + '; no raw database error was printed.'
    if isinstance(error, OSError):
        return stage + ': an operating-system error occurred; no raw error was printed.'
    if isinstance(error, subprocess.TimeoutExpired):
        return stage + ': the fixed reply timed out; delivery is unknown and will not be retried.'
    return stage + ': validation or initialization failed safely.'


def normalize_sender(value: str) -> str:
    if not isinstance(value, str) or len(value) > 254 or not value.isascii():
        raise ValueError('Invalid sender')
    if re.fullmatch(r'\+[1-9][0-9]{6,14}', value):
        return value
    if re.fullmatch(r'[A-Za-z0-9.!#$%&\x27*+/=?^_`{|}~-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+', value):
        return value.lower()
    raise ValueError('Use an exact email address or international phone number')


class Gate:
    """The message source must already be constrained by the database query."""
    def __init__(self, sender: str):
        self.sender = normalize_sender(sender)
        self.seen: set[str] = set()

    def accept(self, guid: object, source: object, service: object, from_me: object,
               chat_count: object, participant_count: object, chat_id: object,
               body: object) -> bool:
        if not isinstance(guid, str) or not 1 <= len(guid) <= 256 or not guid.isascii():
            return False
        if guid in self.seen:
            return False
        if len(self.seen) >= MAX_SEEN:
            # Persistent admission remains authoritative across cache resets.
            self.seen.clear()
        # Consume even malformed records so subsequent reprocessing is rejected.
        self.seen.add(guid)
        try:
            sender = normalize_sender(source)  # type: ignore[arg-type]
            chat = normalize_sender(chat_id)  # type: ignore[arg-type]
        except ValueError:
            return False
        return (sender == self.sender and chat == self.sender and service == 'iMessage'
                and type(from_me) is int and from_me == 0
                and type(chat_count) is int and chat_count == 1
                and type(participant_count) is int and participant_count == 1
                and isinstance(body, str) and body == PING)


# Only a matching sender's new incoming iMessage bodies are retrieved. A message
# associated with multiple chats or a chat with multiple participants is denied.
QUERY = '''
SELECT m.ROWID, m.guid, h.id, m.service, m.is_from_me,
       (SELECT COUNT(*) FROM chat_message_join cm2 WHERE cm2.message_id=m.ROWID),
       (SELECT COUNT(*) FROM chat_handle_join ch WHERE ch.chat_id=c.ROWID),
       c.chat_identifier, m.text
FROM message m
JOIN handle h ON h.ROWID=m.handle_id
JOIN chat_message_join cm ON cm.message_id=m.ROWID
JOIN chat c ON c.ROWID=cm.chat_id
WHERE m.ROWID > ? AND h.id = ? COLLATE BINARY
  AND m.is_from_me = 0 AND m.service = 'iMessage'
  AND EXISTS (SELECT 1 FROM chat_handle_join ch2
              WHERE ch2.chat_id=c.ROWID AND ch2.handle_id=h.ROWID)
ORDER BY m.ROWID ASC LIMIT ?
'''


def initial_cursor(db: sqlite3.Connection) -> int:
    value = db.execute('SELECT COALESCE(MAX(ROWID), 0) FROM message').fetchone()[0]
    if type(value) is not int or value < 0:
        raise RuntimeError('Invalid message database cursor')
    return value


def poll(db: sqlite3.Connection, gate: Gate, cursor: int) -> tuple[int, str | None]:
    rows = db.execute(QUERY, (cursor, gate.sender, MAX_BATCH)).fetchall()
    for row in rows:
        rowid, *fields = row
        if type(rowid) is not int or rowid <= cursor:
            raise RuntimeError('Invalid or ambiguous message ordering')
        cursor = rowid
        if gate.accept(*fields):
            return cursor, fields[0]
    return cursor, None


def open_messages_db(path: Path) -> sqlite3.Connection:
    # SQLite mode=ro never creates or modifies the database. Do not use immutable:
    # Messages may be updating its WAL while this short-lived listener is running.
    # A failed metadata lookup can distinguish an OS access denial or absent file
    # from a generic SQLite open failure without reading any message content.
    if not stat.S_ISREG(path.lstat().st_mode):
        raise RuntimeError('Messages database is not a regular file')
    uri = 'file:' + quote(str(path), safe='/') + '?mode=ro'
    db = sqlite3.connect(uri, uri=True, timeout=1.0)
    try:
        db.execute('PRAGMA query_only=ON')
    except sqlite3.Error:
        db.close()
        raise
    return db


def open_ledger(home: Path, inspect_only: bool = False) -> sqlite3.Connection:
    # The containing Library directory must already belong to the
    # dedicated user. Never follow a symlink for our own state directory/file.
    parent = home / 'Library'
    parent_info = parent.lstat()
    if not stat.S_ISDIR(parent_info.st_mode):
        raise LedgerValidationError('parent_type')
    if parent_info.st_uid != os.geteuid():
        raise LedgerValidationError('parent_owner')
    folder = parent / 'AEGIS Ping Bridge'
    if not inspect_only:
        try:
            folder.mkdir(mode=0o700)
        except FileExistsError:
            pass
    try:
        info = folder.lstat()
    except FileNotFoundError:
        raise LedgerValidationError('folder_missing') from None
    if not stat.S_ISDIR(info.st_mode):
        raise LedgerValidationError('folder_type')
    if info.st_uid != os.geteuid():
        raise LedgerValidationError('folder_owner')
    if stat.S_IMODE(info.st_mode) != 0o700:
        raise LedgerValidationError('folder_mode')
    path = folder / 'replay.sqlite3'
    try:
        info = path.lstat()
        if stat.S_ISLNK(info.st_mode):
            raise LedgerValidationError('file_symlink')
    except FileNotFoundError:
        if inspect_only:
            raise LedgerValidationError('file_missing') from None
    flags = os.O_RDONLY if inspect_only else (os.O_CREAT | os.O_RDWR)
    fd = os.open(path, flags | os.O_NOFOLLOW, 0o600)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode):
            raise LedgerValidationError('file_type')
        if info.st_uid != os.geteuid():
            raise LedgerValidationError('file_owner')
        if stat.S_IMODE(info.st_mode) != 0o600:
            raise LedgerValidationError('file_mode')
        if info.st_nlink != 1:
            raise LedgerValidationError('file_links')
    finally:
        os.close(fd)
    uri = 'file:' + quote(str(path), safe='/') + '?mode=ro'
    db = sqlite3.connect(uri if inspect_only else str(path), uri=inspect_only, timeout=1.0, isolation_level=None)
    try:
        if inspect_only:
            table = db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='consumed'").fetchone()
            if not table:
                raise LedgerValidationError('table_missing')
        else:
            db.execute('CREATE TABLE IF NOT EXISTS consumed (digest BLOB PRIMARY KEY)')
    except (sqlite3.Error, LedgerValidationError):
        db.close()
        raise
    return db


def admit(ledger: sqlite3.Connection, guid: str) -> bool:
    digest = hashlib.sha256(guid.encode('ascii')).digest()
    ledger.execute('BEGIN IMMEDIATE')
    try:
        if ledger.execute('SELECT 1 FROM consumed WHERE digest=?', (digest,)).fetchone():
            ledger.execute('ROLLBACK')
            return False
        if ledger.execute('SELECT COUNT(*) FROM consumed').fetchone()[0] >= MAX_LEDGER_ENTRIES:
            raise RuntimeError('Replay ledger is full')
        ledger.execute('INSERT INTO consumed VALUES (?)', (digest,))
        ledger.execute('COMMIT')
        return True
    except Exception:
        ledger.execute('ROLLBACK')
        raise


def send_fixed_reply(sender: str) -> None:
    script = Path(__file__).resolve().with_name('reply.applescript')
    result = subprocess.run(['/usr/bin/osascript', str(script), sender],
                            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL, timeout=15, check=False)
    if result.returncode != 0:
        raise RuntimeError('Messages did not accept the fixed reply')


@contextlib.contextmanager
def listener_lock(home: Path):
    """Keep one listener per account; never signal an unrelated process."""
    path = home / 'Library' / 'AEGIS Ping Bridge' / 'listener.lock'
    fd = os.open(path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                or stat.S_IMODE(info.st_mode) != 0o600 or info.st_nlink != 1):
            raise RuntimeError('Unsafe listener lock')
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ListenerBusy() from None
        yield
    finally:
        os.close(fd)


def database_identity(path: Path) -> tuple[int, int]:
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode):
        raise RuntimeError('Messages database is not a regular file')
    return info.st_dev, info.st_ino


class DatabaseChanged(Exception):
    pass


def check_identity(path: Path, expected: tuple[int, int]) -> None:
    if database_identity(path) != expected:
        raise DatabaseChanged()


def prepare_messages_db(db: sqlite3.Connection, sender: str) -> None:
    validate_schema(db)
    db.execute('EXPLAIN QUERY PLAN ' + QUERY, (0, sender, MAX_BATCH)).fetchall()


def diagnose_reply() -> int:
    """Fixed no-send checks; no sender, Messages content, database or ledger."""
    checks = (
        ('AppleScript runtime', 'return 1'),
        ('Messages scripting preparation', 'tell application "Messages" to return 1'),
        ('Messages account-count request', 'tell application "Messages" to count accounts'),
    )
    for label, source in checks:
        print(label + ': checking.', flush=True)
        try:
            result = subprocess.run(
                ['/usr/bin/osascript', '-e', source],
                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL, timeout=15, check=False,
            )
        except subprocess.TimeoutExpired:
            print(label + ': timed out; the cause is not established.', flush=True)
            return 2
        except OSError:
            print(label + ': could not start; the cause is not established.', flush=True)
            return 2
        if result.returncode != 0:
            print(label + ': returned an error; details were suppressed for privacy.', flush=True)
            return 2
        print(label + ': passed.', flush=True)
    print('Reply-path checks complete; no message was sent. Delivery remains unverified.', flush=True)
    return 0


def diagnose_target(sender: str) -> int:
    """Check only the approved target; never send or read conversations."""
    checks = (
        ('Connected iMessage account selection', '''on run argv
try
tell application "Messages"
set selectedAccounts to every account whose service type is iMessage and enabled is true and connection status is connected
if (count of selectedAccounts) is 0 then return "NO_ACCOUNT"
if (count of selectedAccounts) is not 1 then return "MULTIPLE_ACCOUNTS"
end tell
return "ONE_MATCH"
on error number errorNumber
if errorNumber is -1743 then return "AUTOMATION_DENIED"
if errorNumber is -1712 then return "APPLE_EVENT_TIMEOUT"
return "ERROR_" & (errorNumber as text)
end try
end run'''),
        ('Approved participant lookup', '''on run argv
if (count of argv) is not 1 then return "INVALID_ARGUMENT"
set allowedHandle to item 1 of argv
try
tell application "Messages"
set selectedAccounts to every account whose service type is iMessage and enabled is true and connection status is connected
if (count of selectedAccounts) is 0 then return "NO_ACCOUNT"
if (count of selectedAccounts) is not 1 then return "MULTIPLE_ACCOUNTS"
set selectedAccount to item 1 of selectedAccounts
set selectedParticipants to every participant of selectedAccount whose handle is allowedHandle
if (count of selectedParticipants) is 0 then return "NO_PARTICIPANT"
if (count of selectedParticipants) is not 1 then return "MULTIPLE_PARTICIPANTS"
end tell
return "ONE_MATCH"
on error number errorNumber
if errorNumber is -1743 then return "AUTOMATION_DENIED"
if errorNumber is -1712 then return "APPLE_EVENT_TIMEOUT"
if errorNumber is -1728 then return "OBJECT_NOT_FOUND"
if errorNumber is -1700 then return "TYPE_ERROR"
return "ERROR_" & (errorNumber as text)
end try
end run'''),
        ('Approved participant lookup by ID', '''on run argv
if (count of argv) is not 1 then return "INVALID_ARGUMENT"
set allowedHandle to item 1 of argv
try
tell application "Messages"
set selectedAccounts to every account whose service type is iMessage and enabled is true and connection status is connected
if (count of selectedAccounts) is 0 then return "NO_ACCOUNT"
if (count of selectedAccounts) is not 1 then return "MULTIPLE_ACCOUNTS"
set selectedAccount to item 1 of selectedAccounts
set accountID to id of selectedAccount
set candidate to participant id (accountID & ":" & allowedHandle) of selectedAccount
if (handle of candidate) is not allowedHandle then return "HANDLE_MISMATCH"
end tell
return "ONE_MATCH"
on error number errorNumber
if errorNumber is -1743 then return "AUTOMATION_DENIED"
if errorNumber is -1712 then return "APPLE_EVENT_TIMEOUT"
if errorNumber is -1728 then return "OBJECT_NOT_FOUND"
if errorNumber is -1700 then return "TYPE_ERROR"
return "ERROR_" & (errorNumber as text)
end try
end run'''),
    )
    messages = {
        b'NO_ACCOUNT': 'no connected iMessage account matched',
        b'MULTIPLE_ACCOUNTS': 'more than one connected iMessage account matched',
        b'NO_PARTICIPANT': 'no participant matched the approved sender',
        b'MULTIPLE_PARTICIPANTS': 'more than one participant matched the approved sender',
        b'AUTOMATION_DENIED': 'macOS reported that Automation access was denied',
        b'APPLE_EVENT_TIMEOUT': 'Messages reported an Apple event timeout',
        b'OBJECT_NOT_FOUND': 'Messages reported an object could not be found',
        b'TYPE_ERROR': 'Messages reported an object type mismatch',
        b'INVALID_ARGUMENT': 'the diagnostic received invalid arguments',
        b'HANDLE_MISMATCH': 'the participant handle did not match the approved sender',
    }
    all_passed = True
    for index, (label, source) in enumerate(checks):
        print(label + ': checking.', flush=True)
        try:
            result = subprocess.run(
                ['/usr/bin/osascript', '-e', source, sender],
                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL, timeout=15, check=False,
            )
        except subprocess.TimeoutExpired:
            print(label + ': timed out; the cause is not established.', flush=True)
            return 2
        except OSError:
            print(label + ': could not start; the cause is not established.', flush=True)
            return 2
        if result.returncode != 0:
            print(label + ': script failed before reporting a category; details were suppressed for privacy.', flush=True)
            if index == 0:
                return 2
            all_passed = False
            continue
        # The fixed script returns only a constant category; never echo raw output.
        response = result.stdout.strip()
        if response != b'ONE_MATCH':
            numeric_error = re.fullmatch(rb'ERROR_(-?[0-9]{1,9})', response)
            description = messages.get(response, 'an unrecognized result was suppressed')
            if numeric_error:
                description = 'Messages scripting error number ' + numeric_error.group(1).decode('ascii')
            print(label + ': ' + description + '.', flush=True)
            if index == 0:
                return 2
            all_passed = False
            continue
        print(label + ': passed.', flush=True)
    print('Target checks complete; no message was sent. Delivery remains unverified.', flush=True)
    return 0 if all_passed else 2


def read_configured_sender(home: Path) -> str:
    runtime = home / 'Library' / 'AEGIS Ping Runtime'
    info = runtime.lstat()
    if (not stat.S_ISDIR(info.st_mode)
            or info.st_uid != os.geteuid()
            or stat.S_IMODE(info.st_mode) != 0o700):
        raise RuntimeError('Unsafe runtime directory')

    fd = os.open(runtime / 'sender.conf',
                 os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, 'rb') as config:
        info = os.fstat(config.fileno())
        if (not stat.S_ISREG(info.st_mode)
                or info.st_uid != os.geteuid()
                or stat.S_IMODE(info.st_mode) != 0o600
                or info.st_nlink != 1):
            raise RuntimeError('Unsafe sender configuration')
        data = config.read(256)

    if not re.fullmatch(rb'\+[1-9][0-9]{6,14}\n', data):
        raise ValueError('Invalid sender configuration')
    return normalize_sender(data.decode('ascii').rstrip('\n'))


def main(argv: list[str] | None = None) -> int:
    stage = 'account or sender validation'
    try:
        args = sys.argv[1:] if argv is None else argv
        if args not in ([], ['--configured'], ['--diagnose'], ['--initialize-diagnose'], ['--diagnose-reply'], ['--diagnose-target']):
            raise ValueError('Unsupported arguments')
        configured = args == ['--configured']
        diagnose = bool(args) and not configured
        initialize = args == ['--initialize-diagnose']
        account = pwd.getpwuid(os.geteuid())
        if os.geteuid() == 0 or account.pw_name != 'AEGISaegis':
            raise RuntimeError('Run only in the dedicated AEGIS macOS account')
        if args == ['--diagnose-reply']:
            return diagnose_reply()
        if args == ['--diagnose-target']:
            return diagnose_target(normalize_sender(input('Approved sender (E.164 or email): ')))
        home = Path(account.pw_dir)
        if configured:
            sender = read_configured_sender(home)
        else:
            sender = None if diagnose else normalize_sender(input('Approved sender (E.164 or email): '))
        stage = 'replay ledger initialization'
        with contextlib.closing(open_ledger(home, inspect_only=diagnose and not initialize)) as ledger:
            if diagnose:
                print('Replay ledger initialization: ready.', flush=True)
            stage = 'read-only Messages database open'
            path = home / 'Library/Messages/chat.db'
            if diagnose:
                with contextlib.closing(open_messages_db(path)) as db:
                    print('Read-only Messages database: opened.', flush=True)
                    return diagnose_startup(db)
            assert sender is not None
            stage = 'listener lock'
            with listener_lock(home):
                stage = 'read-only Messages database open'
                expected = database_identity(path)
                with contextlib.closing(open_messages_db(path)) as db:
                    check_identity(path, expected)
                    stop = threading.Event()
                    previous = {sig: signal.getsignal(sig) for sig in (signal.SIGINT, signal.SIGTERM)}
                    try:
                        for sig in previous:
                            signal.signal(sig, lambda _signum, _frame: stop.set())
                        return run_listener(db, ledger, sender, path, stop)
                    finally:
                        for sig, handler in previous.items():
                            signal.signal(sig, handler)
    except (EOFError, ValueError, RuntimeError, SchemaMismatch, LedgerValidationError, ListenerBusy, DatabaseChanged, sqlite3.Error, OSError, subprocess.TimeoutExpired) as error:
        print('Bridge stopped safely. ' + safe_error(stage, error), file=sys.stderr)
        return 2


def diagnose_startup(db: sqlite3.Connection) -> int:
    stage = 'Messages schema validation'
    try:
        validate_schema(db)
        db.execute('EXPLAIN QUERY PLAN ' + QUERY, (0, '+10000000000', MAX_BATCH)).fetchall()
        print('Messages schema validation: passed.', flush=True)
        stage = 'Messages startup boundary'
        initial_cursor(db)  # Row ID metadata only; never retrieve message text.
        print('Startup boundary: available. Diagnostics complete; no messages were processed or sent.', flush=True)
        return 0
    except (RuntimeError, SchemaMismatch, sqlite3.Error, OSError) as error:
        print('Bridge stopped safely. ' + safe_error(stage, error), file=sys.stderr)
        return 2


def run_listener(db: sqlite3.Connection, ledger: sqlite3.Connection, sender: str,
                 path: Path | None = None, stop: threading.Event | None = None) -> int:
    stage = 'Messages schema validation'
    stop = stop or threading.Event()
    current_db = db
    try:
        prepare_messages_db(current_db, sender)
        gate = Gate(sender)
        stage = 'Messages startup boundary'
        if path is None:
            raise RuntimeError('Messages path required')
        expected = database_identity(path)
        cursor = initial_cursor(current_db)
        next_reply = 0.0
        print('Ready for authorized AEGIS PING messages. Stop with Control-C.', flush=True)
        while not stop.is_set():
            stage = 'Messages polling'
            try:
                check_identity(path, expected)
                if initial_cursor(current_db) < cursor:
                    raise DatabaseChanged()
                cursor, guid = poll(current_db, gate, cursor)
            except (sqlite3.OperationalError, OSError):
                print('Messages database unavailable; attempting bounded recovery.', flush=True)
                current_db.close()
                current_db = None
                for attempt in range(MAX_DB_RETRIES):
                    if stop.wait(min(2 ** attempt, 16)):
                        break
                    try:
                        check_identity(path, expected)
                        candidate = open_messages_db(path)
                        try:
                            check_identity(path, expected)
                            prepare_messages_db(candidate, sender)
                            if initial_cursor(candidate) < cursor:
                                raise DatabaseChanged()
                        except BaseException:
                            candidate.close()
                            raise
                        current_db = candidate
                        print('Messages database access restored.', flush=True)
                        break
                    except (sqlite3.OperationalError, OSError):
                        continue
                if stop.is_set():
                    break
                if current_db is None:
                    print('Messages database recovery exhausted; listener stopped.', file=sys.stderr)
                    return 2
                continue
            if guid:
                delay = max(0.0, next_reply - time.monotonic())
                if stop.wait(delay):
                    break
                check_identity(path, expected)
                stage = 'replay admission'
                if admit(ledger, guid):
                    if stop.is_set():
                        break
                    stage = 'fixed reply submission'
                    next_reply = time.monotonic() + MIN_REPLY_INTERVAL
                    try:
                        send_fixed_reply(sender)
                        print('Fixed reply submitted; delivery is not confirmed.', flush=True)
                    except (RuntimeError, OSError, subprocess.TimeoutExpired) as error:
                        print('Reply attempt failed or timed out; delivery is unknown and will not be retried.', file=sys.stderr, flush=True)
            if stop.wait(POLL_SECONDS):
                break
        print('Listener stopped.', flush=True)
        return 0
    except DatabaseChanged:
        print('Messages database identity or row order changed; listener stopped safely.', file=sys.stderr)
        return 2
    except (RuntimeError, SchemaMismatch, sqlite3.Error, OSError, subprocess.TimeoutExpired) as error:
        print('Bridge stopped safely. ' + safe_error(stage, error), file=sys.stderr)
        return 2
    finally:
        if current_db is not None and current_db is not db:
            current_db.close()


if __name__ == '__main__':
    raise SystemExit(main())
