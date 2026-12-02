import sys
import tempfile
import unittest
import uuid
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from db import Product, build_engine, sessions
from seed import seed
from server import create_app


class Workflows(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.engine = build_engine("sqlite:///" + str(Path(self.temp.name) / "test.db"))
        seed(self.engine)
        self.app = create_app(self.engine)
        self.client = self.app.test_client()

    def tearDown(self):
        self.engine.dispose()
        self.temp.cleanup()

    def order(self, items, key=None, client=None):
        return (client or self.client).post(
            "/api/orders", json={"request_key": key or str(uuid.uuid4()), "items": items},
        )

    def slot(self):
        start = (datetime.now(timezone.utc) + timedelta(days=2)).replace(hour=15, minute=0, second=0, microsecond=0)
        if start.weekday() == 6:
            start += timedelta(days=1)
        return start.isoformat()

    def test_seed_does_not_restore_sold_inventory(self):
        self.assertEqual(self.order([{"product_id": 1, "quantity": 1}]).status_code, 201)
        seed(self.engine)
        with sessions(self.engine)() as db:
            self.assertEqual(db.get(Product, 1).stock, 0)
        self.assertEqual(len(self.client.get("/api/garage").json), 2)

    def test_catalog_filters_and_part_fitment(self):
        cars = self.client.get("/api/catalog?make=Toyota&max_price=30000&max_km=20000").json
        self.assertEqual([p["id"] for p in cars], [1])
        parts = self.client.get("/api/catalog?kind=part&make=Toyota&model=Corolla&year=2021").json
        self.assertEqual({p["id"] for p in parts}, {101, 103, 104, 108})
        self.assertEqual(self.client.get("/api/catalog?max_price=nan").status_code, 400)

    def test_checkout_is_idempotent_and_server_prices(self):
        key = str(uuid.uuid4())
        items = [{"product_id": 1, "quantity": 1}, {"product_id": 101, "quantity": 2}]
        first = self.order(items, key)
        self.assertEqual(first.status_code, 201)
        self.assertEqual(first.json["total_cents"], 2590000 + 2 * 1895)
        replay = self.order(items, key)
        self.assertEqual(replay.status_code, 200)
        self.assertEqual(first.json, replay.json)
        self.assertEqual(self.order([{"product_id": 101, "quantity": 1}], key).status_code, 409)

    def test_failed_cart_rolls_back_all_stock(self):
        response = self.order([{"product_id": 101, "quantity": 2}, {"product_id": 102, "quantity": 20}])
        self.assertEqual(response.status_code, 409)
        with sessions(self.engine)() as db:
            self.assertEqual(db.get(Product, 101).stock, 15)
        self.assertEqual(self.client.get("/api/orders").json, [])

    def test_invalid_quantities_and_duplicates(self):
        for items in [
            [{"product_id": 1, "quantity": 2}],
            [{"product_id": 101, "quantity": -1}],
            [{"product_id": 101, "quantity": True}],
            [{"product_id": 101, "quantity": 1}, {"product_id": 101, "quantity": 1}],
        ]:
            self.assertEqual(self.order(items).status_code, 400)

    def test_parallel_buyers_cannot_sell_same_car_twice(self):
        def buy(_):
            with self.app.test_client() as client:
                return self.order([{"product_id": 2, "quantity": 1}], client=client).status_code
        with ThreadPoolExecutor(max_workers=2) as pool:
            self.assertEqual(sorted(pool.map(buy, range(2))), [201, 409])

    def test_booking_owned_car_conflict_cancel_and_rebook(self):
        vehicle = self.client.get("/api/garage").json[0]["id"]
        data = {"vehicle_id": vehicle, "service": "oil", "starts_at": self.slot()}
        created = self.client.post("/api/appointments", json=data)
        self.assertEqual(created.status_code, 201)
        self.assertEqual(self.client.post("/api/appointments", json=data).status_code, 409)
        self.assertEqual(self.client.delete("/api/appointments/" + created.json["id"]).status_code, 200)
        self.assertEqual(self.client.post("/api/appointments", json=data).status_code, 201)
        data["vehicle_id"] = str(uuid.uuid4())
        self.assertEqual(self.client.post("/api/appointments", json=data).status_code, 404)

    def test_workshop_capacity_three_bays(self):
        for id_ in (1, 2, 3):
            self.assertEqual(self.order([{"product_id": id_, "quantity": 1}]).status_code, 201)
        vehicles = self.client.get("/api/garage").json
        statuses = [
            self.client.post("/api/appointments", json={
                "vehicle_id": v["id"], "service": "inspection", "starts_at": self.slot(),
            }).status_code for v in vehicles
        ]
        self.assertEqual(statuses, [201, 201, 201, 409])

    def test_invalid_booking_dates(self):
        vehicle = self.client.get("/api/garage").json[0]["id"]
        for start in ["2020-01-01T15:00:00Z", "2039-01-01T15:00:00Z", "tomorrow", self.slot()[:19]]:
            self.assertEqual(self.client.post("/api/appointments", json={
                "vehicle_id": vehicle, "service": "oil", "starts_at": start,
            }).status_code, 400)

    def test_home_assets_and_health(self):
        for path in ("/", "/static/app.js", "/static/style.css", "/health/live", "/health/ready"):
            with self.client.get(path) as response:
                self.assertEqual(response.status_code, 200)
        self.assertEqual(self.client.post("/api/orders", json=[]).status_code, 400)


if __name__ == "__main__":
    unittest.main()
