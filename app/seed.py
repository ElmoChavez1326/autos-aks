import json
import uuid

from sqlalchemy import select

from db import Base, Product, Vehicle, build_engine, sessions

CUSTOMER = "cliente-demo"


def seed(engine):
    Base.metadata.create_all(engine)
    cars = [
        (1, "Toyota Corolla LE", 2024, 2590000, 18500, "Sedan", "Gasolina", "Toyota", "Corolla", "Azul"),
        (2, "Honda Civic Sport", 2023, 2790000, 29000, "Sedan", "Gasolina", "Honda", "Civic", "Rojo"),
        (3, "Mazda CX-5 GS", 2024, 3290000, 14500, "SUV", "Gasolina", "Mazda", "CX-5", "Gris"),
        (4, "Ford F-150 XLT", 2022, 4190000, 62000, "Pickup", "Gasolina", "Ford", "F-150", "Azul"),
        (5, "Hyundai IONIQ 5", 2023, 3890000, 31000, "SUV", "Electrico", "Hyundai", "IONIQ 5", "Plata"),
        (6, "Toyota RAV4 Hybrid", 2024, 3990000, 22000, "SUV", "Hibrido", "Toyota", "RAV4", "Verde"),
        (7, "Kia Seltos EX", 2023, 2690000, 33000, "SUV", "Gasolina", "Kia", "Seltos", "Blanco"),
        (8, "Volkswagen Golf GTI", 2022, 3190000, 41000, "Hatchback", "Gasolina", "Volkswagen", "Golf", "Rojo"),
        (9, "Honda CR-V Touring", 2024, 4290000, 16000, "SUV", "Hibrido", "Honda", "CR-V", "Negro"),
        (10, "Toyota Corolla LE vendido", 2021, 1990000, 74000, "Sedan", "Gasolina", "Toyota", "Corolla", "Blanco"),
    ]
    with sessions(engine).begin() as db:
        for id_, name, year, price, km, body, fuel, make, model, color in cars:
            if db.get(Product, id_):
                continue
            details = dict(
                year=year, km=km, body=body, fuel=fuel, make=make, model=model,
                color=color, transmission="Automatica", location="Toronto",
                vin=f"DEMO{id_:013d}", warranty="Garantia demo de 90 dias",
            )
            db.add(Product(
                id=id_, kind="car", name=name, price_cents=price,
                stock=0 if id_ == 10 else 1, details=json.dumps(details),
            ))
        parts = [
            (101, "Filtro de aceite", 1895, "Motor", "Toyota", "Corolla", 2019, 2025),
            (102, "Pastillas de freno delanteras", 8995, "Frenos", "Honda", "Civic", 2022, 2025),
            (103, "Filtro de aire de cabina", 2495, "Filtros", "Toyota", "Corolla", 2019, 2025),
            (104, "Limpiaparabrisas 26 pulgadas", 2995, "Accesorios", "*", "*", 2000, 2030),
            (105, "Kit de mantenimiento", 12995, "Motor", "Mazda", "CX-5", 2020, 2025),
            (106, "Tapetes de invierno", 7995, "Accesorios", "Ford", "F-150", 2021, 2025),
            (107, "Filtro de cabina electrico", 3495, "Filtros", "Hyundai", "IONIQ 5", 2022, 2025),
            (108, "Kit de emergencia", 5995, "Accesorios", "*", "*", 2000, 2030),
        ]
        for id_, name, price, category, make, model, start, end in parts:
            if not db.get(Product, id_):
                db.add(Product(
                    id=id_, kind="part", name=name, price_cents=price, stock=15,
                    details=json.dumps(dict(
                        category=category, make=make, model=model,
                        year_from=start, year_to=end, sku=f"DEMO-P{id_}",
                        compatibility="Compatibilidad ilustrativa; no usar para reparaciones reales",
                    )),
                ))
        db.flush()
        if not db.scalar(select(Vehicle).where(Vehicle.product_id == 10)):
            db.add(Vehicle(
                id=str(uuid.uuid5(uuid.NAMESPACE_DNS, "autos-demo-vehicle")),
                customer=CUSTOMER, product_id=10, vin="DEMO0000000000010",
            ))


if __name__ == "__main__":
    seed(build_engine())
    print("Schema y datos genericos listos; seed idempotente, sin reponer inventario vendido.")
