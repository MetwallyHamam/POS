from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os

import pyodbc

from catalog_categories import category_request
from catalog_import import import_items
from local_auth import database_cursor, organization_workspace, organizations, sign_in, sign_out
from price_workbook import price_request
from pricing_api import pricing_request, publish_tax_policy
from retail_catalog import create_item, item_barcodes, item_units, list_items, resolve_barcode, update_item


class HealthHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path in ("/api/health", "/health"):
            self.send_json(200, {"status": "ok"})
        elif self.path in ("/api/ready", "/ready"):
            self.run_database_action(HealthHandler.check_database)
        elif self.path in ("/api/organizations", "/organizations"):
            self.run_database_action(organizations)
        elif self.path.partition("?")[0] in ("/api/workspace", "/workspace"):
            self.run_database_action(organization_workspace)
        elif self.path.partition("?")[0] in ("/api/v1/barcodes/resolve", "/v1/barcodes/resolve"):
            self.run_database_action(resolve_barcode)
        elif self.path.partition("?")[0] in ("/api/v1/items", "/v1/items"):
            self.run_database_action(list_items)
        elif self.path.partition("?")[0] in ("/api/v1/item-barcodes", "/v1/item-barcodes"):
            self.run_database_action(item_barcodes)
        elif self.path.partition("?")[0] in ("/api/v1/item-units", "/v1/item-units"):
            self.run_database_action(item_units)
        elif self.path.partition("?")[0] in (
            "/api/v1/categories", "/v1/categories", "/api/v1/item-categories", "/v1/item-categories",
            "/api/v1/units", "/v1/units",
        ):
            self.run_database_action(category_request)
        else:
            self.send_error(404)

    def do_POST(self):
        if self.path in ("/api/auth/sign-in", "/auth/sign-in"):
            self.run_database_action(sign_in)
        elif self.path in ("/api/auth/sign-out", "/auth/sign-out"):
            self.run_database_action(sign_out)
        elif self.path.partition("?")[0] in ("/api/v1/items", "/v1/items"):
            self.run_database_action(create_item)
        elif self.path.partition("?")[0] in ("/api/v1/item-import", "/v1/item-import"):
            self.run_database_action(import_items)
        elif self.path.partition("?")[0] in ("/api/v1/price-workbook", "/v1/price-workbook"):
            self.run_database_action(price_request)
        elif self.path.partition("?")[0] in ("/api/v1/pricing/quote", "/v1/pricing/quote"):
            self.run_database_action(pricing_request)
        elif self.path.partition("?")[0] in ("/api/v1/pricing/tax-policy", "/v1/pricing/tax-policy"):
            self.run_database_action(publish_tax_policy)
        elif self.path.partition("?")[0] in ("/api/v1/categories", "/v1/categories", "/api/v1/units", "/v1/units"):
            self.run_database_action(category_request)
        else:
            self.send_error(404)

    def do_PUT(self):
        if self.path.partition("?")[0] in ("/api/v1/items", "/v1/items"):
            self.run_database_action(update_item)
        elif self.path.partition("?")[0] in ("/api/v1/item-barcodes", "/v1/item-barcodes"):
            self.run_database_action(item_barcodes)
        elif self.path.partition("?")[0] in ("/api/v1/item-units", "/v1/item-units"):
            self.run_database_action(item_units)
        elif self.path.partition("?")[0] in (
            "/api/v1/item-categories", "/v1/item-categories",
            "/api/v1/category-item-code", "/v1/category-item-code",
        ):
            self.run_database_action(category_request)
        else:
            self.send_error(404)

    def run_database_action(self, action):
        try:
            action(self)
        except pyodbc.Error as error:
            self.log_error("Database operation failed (ODBC state %s)", error.args[0])
            self.send_json(503, {"status": "unavailable"})

    def check_database(self):
        with database_cursor() as cursor:
            cursor.execute(
                "SELECT CONVERT(VARCHAR(23), CAST(clock.ServerTime AS DATETIME2(3)), 126)"
                " + DATENAME(TZOFFSET, clock.ServerTime)"
                " FROM (VALUES (SYSDATETIMEOFFSET())) AS clock(ServerTime)"
            )
            server_datetime = cursor.fetchone()[0]
        self.send_json(200, {"status": "ready", "database": "ok", "server_datetime": server_datetime})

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
