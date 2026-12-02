import os
import uuid
from datetime import datetime, timezone

from sqlalchemy import insert, select, update

from db import Order, OrderLine, Product, build_engine
from seed import CUSTOMER


def verify(engine):
    if engine.dialect.name != "mssql":
        raise RuntimeError("Esta verificacion requiere SQL MI real, no SQLite.")
    with engine.connect() as connection:
        transaction = connection.begin()
        try:
            product = connection.execute(
                select(Product.id, Product.price_cents).where(
                    Product.kind == "part", Product.stock > 0,
                ).order_by(Product.id)
            ).first()
            if not product:
                raise RuntimeError("No hay repuesto disponible para verificar DML con rollback.")
            changed = connection.execute(
                update(Product).where(Product.id == product.id, Product.stock > 0)
                .values(stock=Product.stock - 1)
            ).rowcount
            if changed != 1:
                raise RuntimeError("No se pudo reservar inventario.")
            id_ = str(uuid.uuid4())
            connection.execute(insert(Order).values(
                id=id_, customer=CUSTOMER, request_key=str(uuid.uuid4()),
                request_hash="0" * 64, total_cents=product.price_cents,
                created_at=datetime.now(timezone.utc).replace(tzinfo=None),
            ))
            connection.execute(insert(OrderLine).values(
                order_id=id_, product_id=product.id, quantity=1, unit_price_cents=product.price_cents,
            ))
        finally:
            transaction.rollback()
    print("SQL MI: SELECT y DML transaccional correctos; cambios de prueba revertidos.")


if __name__ == "__main__":
    if not os.getenv("SQL_SERVER"):
        raise SystemExit("SQL_SERVER requerido. Ejecutar dentro del pod con workload identity.")
    verify(build_engine())
