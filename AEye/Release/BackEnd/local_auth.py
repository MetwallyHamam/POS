from contextlib import closing, contextmanager
import hashlib
import hmac
import json
import os
import re
import secrets
import threading
from urllib.parse import parse_qs, urlsplit
from uuid import UUID

import pyodbc


LOGIN_PATTERN = re.compile(r"[a-z0-9][a-z0-9._-]{0,99}", re.ASCII)
TOKEN_PATTERN = re.compile(r"[A-Za-z0-9_-]{43}", re.ASCII)
PASSWORD_ITERATIONS = 600_000
login_slots = threading.BoundedSemaphore(4)


@contextmanager
def database_cursor():
    with closing(pyodbc.connect(
        os.environ["AEYE_DATABASE_CONNECTION"], timeout=3, autocommit=True
    )) as connection:
        connection.timeout = 5
        with closing(connection.cursor()) as cursor:
            yield cursor


def password_digest(password, salt):
    return hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, PASSWORD_ITERATIONS)


def token_digest(token):
    return pyodbc.Binary(hashlib.sha256(token.encode("ascii")).digest())


def request_token(headers):
    scheme, separator, value = headers.get("Authorization", "").partition(" ")
    if separator and scheme.lower() == "bearer" and TOKEN_PATTERN.fullmatch(value):
        return value
    return None


def sign_in(handler):
    try:
        size = int(handler.headers.get("Content-Length", ""))
        if not 1 <= size <= 4096:
            raise ValueError
        if handler.headers.get_content_type() != "application/json":
            raise ValueError
        credentials = json.loads(handler.rfile.read(size))
        login = credentials["login"].strip().lower()
        password = credentials["password"]
        if not LOGIN_PATTERN.fullmatch(login) or not isinstance(password, str):
            raise ValueError
        if not 1 <= len(password.encode("utf-8")) <= 1024:
            raise ValueError
    except (ValueError, TypeError, KeyError, AttributeError):
        handler.send_json(400, {"error": "invalid_request"})
        return

    if not login_slots.acquire(blocking=False):
        handler.send_json(429, {"error": "try_again"})
        return

    try:
        with database_cursor() as cursor:
            cursor.execute("EXEC sec.BeginLocalSignIn @LoginName = ?", login)
            record = cursor.fetchone()
            salt = bytes(record.PasswordSalt) if record else bytes(16)
            expected = bytes(record.PasswordHash) if record else bytes(32)
            digest = password_digest(password, salt)
            if not hmac.compare_digest(digest, expected) or not record:
                handler.send_json(401, {"error": "invalid_credentials"})
                return

            token = secrets.token_urlsafe(32)
            cursor.execute(
                "EXEC sec.OpenSignInSession @UserAccountID = ?, @PasswordHash = ?, @TokenHash = ?",
                record.UserAccountID, pyodbc.Binary(digest), token_digest(token),
            )
            if not cursor.fetchone()[0]:
                handler.send_json(401, {"error": "invalid_credentials"})
                return
            handler.send_json(200, {"token": token})
    finally:
        login_slots.release()


def sign_out(handler):
    token = request_token(handler.headers)
    if not token:
        handler.send_json(401, {"error": "authentication_required"})
        return

    with database_cursor() as cursor:
        cursor.execute("EXEC sec.CloseSignInSession @TokenHash = ?", token_digest(token))
        closed = cursor.fetchone()[0]
    if closed:
        handler.send_json(200, {"status": "signed_out"})
    else:
        handler.send_json(401, {"error": "authentication_required"})


def organizations(handler):
    token = request_token(handler.headers)
    if not token:
        handler.send_json(401, {"error": "authentication_required"})
        return

    with database_cursor() as cursor:
        cursor.execute("EXEC sec.ListSessionOrganizations @TokenHash = ?", token_digest(token))
        rows = cursor.fetchall()
    if not rows:
        handler.send_json(401, {"error": "authentication_required"})
        return

    handler.send_json(200, {"organizations": [
        {"id": str(row.PublicID), "name": row.DisplayName} for row in rows if row.PublicID
    ]})


def organization_workspace(handler):
    token = request_token(handler.headers)
    if not token:
        handler.send_json(401, {"error": "authentication_required"})
        return

    try:
        query = parse_qs(urlsplit(handler.path).query, strict_parsing=True, max_num_fields=1)
        organization, = query["organization"]
        organization = str(UUID(organization))
    except (KeyError, ValueError):
        handler.send_json(400, {"error": "invalid_organization"})
        return

    with database_cursor() as cursor:
        cursor.execute(
            "EXEC sec.GetSessionOrganizationWorkspace @TokenHash = ?, @OrganizationPublicID = ?",
            token_digest(token), organization,
        )
        result = cursor.fetchone()

    if result.StatusCode == 200:
        handler.send_json(200, json.loads(result.Workspace))
    elif result.StatusCode == 401:
        handler.send_json(401, {"error": "authentication_required"})
    else:
        handler.send_json(403, {"error": "organization_unavailable"})
