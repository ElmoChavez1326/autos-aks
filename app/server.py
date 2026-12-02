import hashlib
import json
import os
import uuid
from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo

from flask import Flask, jsonify, render_template, request
from sqlalchemy import delete, select, text, update
from sqlalchemy.exc import IntegrityError, SQLAlchemyError

from db import Appointment, BookingSlot, Order, OrderLine, Product, Vehicle, build_engine, sessions
from seed import CUSTOMER

SERVICES = {"oil": "Aceite y filtro", "inspection": "Inspeccion preventiva", "tires": "Revision de neumaticos"}


class BusinessError(Exception):
    def __init__(self, message, status=400):
        self.message, self.status = message, status


def product_json(product):
    return dict(
        id=product.id, kind=product.kind, name=product.name,
        price_cents=product.price_cents, stock=product.stock, **json.loads(product.details),
    )


def create_app(engine=None):
    app = Flask(__name__)
    app.config["MAX_CONTENT_LENGTH"] = 16384
    app.json.ensure_ascii = False
    engine = engine if engine is not None else build_engine()
    factory = sessions(engine)
    app.extensions["db_engine"] = engine

    @app.after_request
    def headers(response):
        response.headers["X-Content-Type-Options"] = "nosniff"
        response.headers["Referrer-Policy"] = "same-origin"
        response.headers["Content-Security-Policy"] = (
            "default-src 'self'; style-src 'self'; script-src 'self'; "
            "img-src 'self' data:; frame-ancestors 'none'; base-uri 'self'; form-action 'self'"
        )
        if request.path.startswith("/api"):
            response.headers["Cache-Control"] = "no-store"
        return response

    @app.errorhandler(BusinessError)
    def business_error(error):
        return jsonify(error=error.message), error.status

    @app.errorhandler(IntegrityError)
    def conflict(error):
        return jsonify(error="Conflicto de inventario o cita. Actualiza y vuelve a intentar."), 409

    @app.errorhandler(SQLAlchemyError)
    def database_error(error):
        app.logger.error("Database operation failed: %s", type(error).__name__)
        return jsonify(error="Base de datos temporalmente no disponible."), 503

    def body():
        value = request.get_json(silent=True)
        if not isinstance(value, dict):
            raise BusinessError("Se requiere un objeto JSON.")
        return value

    @app.get("/")
    def home():
        return render_template("index.html")

    @app.get("/health/live")
    def live():
        return jsonify(status="ok")

    @app.get("/health/ready")
    def ready():
        with factory() as db:
            db.execute(text("SELECT 1"))
            db.scalar(select(Product.id).limit(1))
        return jsonify(status="ready")

    @app.get("/api/catalog")
    def catalog():
        kind = request.args.get("kind", "car")
        if kind not in ("car", "part"):
            raise BusinessError("Tipo de producto invalido.")
        with factory() as db:
            products = [
                product_json(p) for p in db.scalars(
                    select(Product).where(Product.kind == kind, Product.stock > 0).order_by(Product.id)
                )
            ]
        term = request.args.get("q", "").casefold()
        products = [p for p in products if term in p["name"].casefold()]
        if request.args.get("make"):
            products = [p for p in products if p["make"] in ("*", request.args["make"])]
        if request.args.get("model"):
            products = [p for p in products if p["model"] in ("*", request.args["model"])]
        for param in ("max_price", "max_km", "year"):
            raw = request.args.get(param)
            if raw is not None:
                try:
                    value = int(raw)
                    if value < 0:
                        raise ValueError()
                except ValueError:
                    raise BusinessError(f"{param} debe ser un entero positivo.") from None
                if param == "max_price":
                    products = [p for p in products if p["price_cents"] <= value * 100]
                elif param == "max_km" and kind == "car":
                    products = [p for p in products if p["km"] <= value]
                elif param == "year":
                    products = [
                        p for p in products if
                        (p["year"] == value if kind == "car" else p["year_from"] <= value <= p["year_to"])
                    ]
        return jsonify(products)

    @app.get("/api/garage")
    def garage():
        with factory() as db:
            return jsonify([
                dict(id=v.id, vin=v.vin, product=product_json(db.get(Product, v.product_id)))
                for v in db.scalars(select(Vehicle).where(Vehicle.customer == CUSTOMER))
            ])

    @app.get("/api/orders")
    def orders():
        with factory() as db:
            return jsonify([
                dict(id=o.id, total_cents=o.total_cents, created_at=o.created_at.isoformat(),
                     payment="simulado", currency="CAD")
                for o in db.scalars(
                    select(Order).where(Order.customer == CUSTOMER).order_by(Order.created_at.desc())
                )
            ])

    @app.post("/api/orders")
    def checkout():
        data = body()
        try:
            key = str(uuid.UUID(str(data.get("request_key", ""))))
        except ValueError:
            raise BusinessError("request_key debe ser UUID.") from None
        lines = data.get("items")
        if not isinstance(lines, list) or not 1 <= len(lines) <= 30:
            raise BusinessError("El carrito debe contener de 1 a 30 productos.")
        normalized = {}
        for line in lines:
            if not isinstance(line, dict):
                raise BusinessError("Linea de carrito invalida.")
            id_, qty = line.get("product_id"), line.get("quantity")
            if type(id_) is not int or not 1 <= id_ <= 2147483647 or type(qty) is not int or not 1 <= qty <= 20 or id_ in normalized:
                raise BusinessError("Producto repetido o cantidad invalida (1-20).")
            normalized[id_] = qty
        fingerprint = hashlib.sha256(
            json.dumps(sorted(normalized.items())).encode()
        ).hexdigest()

        def result(order):
            return dict(id=order.id, total_cents=order.total_cents, currency="CAD", payment="simulado")

        try:
            with factory.begin() as db:
                previous = db.scalar(select(Order).where(Order.request_key == key))
                if previous:
                    if previous.customer != CUSTOMER or previous.request_hash != fingerprint:
                        raise BusinessError("Clave de pedido reutilizada con otro carrito.", 409)
                    return jsonify(result(previous)), 200
                order = Order(
                    id=str(uuid.uuid4()), customer=CUSTOMER, request_key=key,
                    request_hash=fingerprint, total_cents=0,
                    created_at=datetime.now(timezone.utc).replace(tzinfo=None),
                )
                db.add(order)
                db.flush()
                total = 0
                for id_, qty in sorted(normalized.items()):
                    product = db.get(Product, id_)
                    if not product or (product.kind == "car" and qty != 1):
                        raise BusinessError("Producto o cantidad de autos invalida.")
                    # The conditional update makes stock reservation atomic across replicas.
                    changed = db.execute(
                        update(Product).where(Product.id == id_, Product.stock >= qty)
                        .values(stock=Product.stock - qty).execution_options(synchronize_session=False)
                    ).rowcount
                    if changed != 1:
                        raise BusinessError(f"Sin existencias: {product.name}", 409)
                    total += product.price_cents * qty
                    db.add(OrderLine(
                        order_id=order.id, product_id=id_, quantity=qty,
                        unit_price_cents=product.price_cents,
                    ))
                    if product.kind == "car":
                        db.add(Vehicle(
                            id=str(uuid.uuid4()), customer=CUSTOMER, product_id=id_,
                            vin=json.loads(product.details)["vin"],
                        ))
                order.total_cents = total
            return jsonify(result(order)), 201
        except IntegrityError:
            # A concurrent replay can race the first lookup; recover the committed order.
            with factory() as db:
                previous = db.scalar(select(Order).where(Order.request_key == key))
                if previous and previous.customer == CUSTOMER and previous.request_hash == fingerprint:
                    return jsonify(result(previous)), 200
            raise

    @app.get("/api/appointments")
    def appointments():
        with factory() as db:
            return jsonify([
                dict(id=a.id, vehicle_id=a.vehicle_id, service=a.service,
                     service_name=SERVICES[a.service], starts_at=a.starts_at.isoformat() + "Z",
                     status=a.status)
                for a in db.scalars(
                    select(Appointment).join(Vehicle).where(Vehicle.customer == CUSTOMER)
                    .order_by(Appointment.starts_at)
                )
            ])

    @app.post("/api/appointments")
    def book():
        data = body()
        service = data.get("service")
        if not isinstance(service, str) or service not in SERVICES:
            raise BusinessError("Servicio invalido.")
        try:
            start = datetime.fromisoformat(str(data.get("starts_at", "")).replace("Z", "+00:00"))
            if start.tzinfo is None:
                raise ValueError()
            start = start.astimezone(timezone.utc)
        except ValueError:
            raise BusinessError("Fecha ISO 8601 con zona horaria requerida.") from None
        now = datetime.now(timezone.utc)
        local = start.astimezone(ZoneInfo("America/Toronto"))
        if not now < start <= now + timedelta(days=90):
            raise BusinessError("La cita debe estar en los proximos 90 dias.")
        if local.weekday() == 6 or not 8 <= local.hour < 17 or local.minute not in (0, 30) or local.second or local.microsecond:
            raise BusinessError("Horario Toronto: lunes a sabado, 08:00-17:00, turnos de 30 minutos.")
        start = start.replace(tzinfo=None)
        with factory.begin() as db:
            vehicle = db.get(Vehicle, str(data.get("vehicle_id", "")))
            if not vehicle or vehicle.customer != CUSTOMER:
                raise BusinessError("Solo se pueden agendar autos vendidos de tu garaje.", 404)
            slots = list(db.scalars(select(BookingSlot).where(BookingSlot.starts_at == start)))
            if any(s.vehicle_id == vehicle.id for s in slots):
                raise BusinessError("El auto ya tiene una cita en ese horario.", 409)
            bay = next((b for b in range(1, 4) if b not in {s.bay for s in slots}), None)
            if bay is None:
                raise BusinessError("No hay cupos en ese horario.", 409)
            appointment = Appointment(
                id=str(uuid.uuid4()), vehicle_id=vehicle.id,
                service=service, starts_at=start, status="programada",
            )
            db.add(appointment)
            db.flush()
            db.add(BookingSlot(
                starts_at=start, bay=bay, vehicle_id=vehicle.id, appointment_id=appointment.id,
            ))
        return jsonify(id=appointment.id, status="programada"), 201

    @app.delete("/api/appointments/<appointment_id>")
    def cancel(appointment_id):
        with factory.begin() as db:
            appointment = db.scalar(
                select(Appointment).join(Vehicle).where(
                    Appointment.id == appointment_id, Vehicle.customer == CUSTOMER,
                )
            )
            if not appointment:
                raise BusinessError("Cita no encontrada.", 404)
            db.execute(delete(BookingSlot).where(BookingSlot.appointment_id == appointment.id))
            appointment.status = "cancelada"
        return jsonify(status="cancelada")

    return app


if __name__ == "__main__":
    create_app().run(host="127.0.0.1", port=int(os.getenv("PORT", "8080")), debug=False)
