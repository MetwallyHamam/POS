from contextlib import closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os

import pyodbc


class HealthHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path in ("/api/health", "/health"):
            self.send_json(200, {"status": "ok"})
        elif self.path in ("/api/ready", "/ready"):
            self.check_database()
        else:
            self.send_error(404)

    def check_database(self):
        try:
            with closing(pyodbc.connect(
                os.environ["AEYE_DATABASE_CONNECTION"], timeout=3
            )) as connection:
                connection.timeout = 3
                with closing(connection.cursor()) as cursor:
                    cursor.execute("SELECT 1")
                    cursor.fetchone()
        except pyodbc.Error as error:
            self.log_error("Database readiness check failed (ODBC state %s)", error.args[0])
            self.send_json(503, {"status": "unavailable", "database": "unavailable"})
            return

        self.send_json(200, {"status": "ready", "database": "ok"})

    def send_json(self, code, payload):
        body = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", int(os.environ["HTTP_PLATFORM_PORT"])), HealthHandler) as server:
        server.serve_forever()
