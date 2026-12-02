import os
import sys
import tempfile
import threading
import unittest
from datetime import datetime, timedelta
from pathlib import Path

from werkzeug.serving import make_server

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from db import build_engine
from seed import seed
from server import create_app


@unittest.skipUnless(os.getenv("RUN_BROWSER_TESTS") == "1", "Activar RUN_BROWSER_TESTS=1 para Chromium.")
class BrowserWorkflow(unittest.TestCase):
    def test_purchase_garage_parts_and_service_over_http(self):
        from playwright.sync_api import expect, sync_playwright

        with tempfile.TemporaryDirectory() as temp:
            engine = build_engine("sqlite:///" + str(Path(temp) / "browser.db"))
            seed(engine)
            server = make_server("127.0.0.1", 0, create_app(engine), threaded=True)
            thread = threading.Thread(target=server.serve_forever)
            thread.start()
            try:
                with sync_playwright() as playwright:
                    browser = playwright.chromium.launch()
                    try:
                        page = browser.new_page(timezone_id="America/Toronto")
                        failures = []
                        page.on("pageerror", lambda error: failures.append(str(error)))
                        page.goto(f"http://127.0.0.1:{server.server_port}")
                        expect(page.locator("#car-grid .card")).to_have_count(9)
                        page.locator('#car-grid button[data-add="1"]').click()
                        page.get_by_role("button", name="Carrito (1)").click()
                        page.get_by_role("button", name="Confirmar pedido simulado").click()
                        expect(page.locator("#message")).to_contain_text("confirmado")
                        page.get_by_role("button", name="Mi garaje y servicio", exact=True).click()
                        expect(page.locator("#garage-grid .card")).to_have_count(2)
                        page.locator("#vehicle").select_option(label="Toyota Corolla LE (2024)")
                        start = (datetime.now() + timedelta(days=2)).replace(hour=10, minute=0, second=0, microsecond=0)
                        if start.weekday() == 6:
                            start += timedelta(days=1)
                        page.locator("#starts-at").fill(start.strftime("%Y-%m-%dT%H:%M"))
                        page.get_by_role("button", name="Confirmar cita").click()
                        expect(page.locator("#appointments")).to_contain_text("programada")
                        page.get_by_role("button", name="Cancelar cita").click()
                        expect(page.locator("#appointments")).to_contain_text("cancelada")
                        page.get_by_role("button", name="Partes y accesorios", exact=True).click()
                        page.locator("#fitment").select_option(label="Toyota Corolla LE (2024)")
                        page.get_by_role("button", name="Buscar partes").click()
                        expect(page.locator("#part-grid .card")).to_have_count(4)
                        page.locator('#part-grid button[data-add="101"]').click()
                        page.get_by_role("button", name="Carrito (1)").click()
                        page.get_by_role("button", name="Confirmar pedido simulado").click()
                        expect(page.locator("#message")).to_contain_text("confirmado")
                        page.set_viewport_size({"width": 390, "height": 844})
                        self.assertTrue(page.evaluate("document.documentElement.scrollWidth <= window.innerWidth"))
                        self.assertEqual(failures, [])
                    finally:
                        browser.close()
            finally:
                server.shutdown()
                thread.join(timeout=10)
                server.server_close()
                engine.dispose()
