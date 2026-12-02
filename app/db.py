import os
import struct
from datetime import datetime

from sqlalchemy import (
    CheckConstraint, DateTime, ForeignKey, Integer, String, Text,
    UniqueConstraint, create_engine, event,
)
from sqlalchemy.engine import URL
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column, sessionmaker


class Base(DeclarativeBase):
    pass


class Product(Base):
    __tablename__ = "products"
    id: Mapped[int] = mapped_column(primary_key=True, autoincrement=False)
    kind: Mapped[str] = mapped_column(String(10))
    name: Mapped[str] = mapped_column(String(150))
    price_cents: Mapped[int] = mapped_column(Integer)
    stock: Mapped[int] = mapped_column(Integer)
    details: Mapped[str] = mapped_column(Text)
    __table_args__ = (
        CheckConstraint("stock >= 0"),
        CheckConstraint("price_cents > 0"),
        CheckConstraint("kind IN ('car', 'part')"),
    )


class Order(Base):
    __tablename__ = "orders"
    id: Mapped[str] = mapped_column(String(36), primary_key=True)
    customer: Mapped[str] = mapped_column(String(50), index=True)
    request_key: Mapped[str] = mapped_column(String(36), unique=True)
    request_hash: Mapped[str] = mapped_column(String(64))
    total_cents: Mapped[int] = mapped_column(Integer)
    created_at: Mapped[datetime] = mapped_column(DateTime)


class OrderLine(Base):
    __tablename__ = "order_lines"
    order_id: Mapped[str] = mapped_column(ForeignKey("orders.id"), primary_key=True)
    product_id: Mapped[int] = mapped_column(ForeignKey("products.id"), primary_key=True)
    quantity: Mapped[int] = mapped_column(Integer)
    unit_price_cents: Mapped[int] = mapped_column(Integer)


class Vehicle(Base):
    __tablename__ = "vehicles"
    id: Mapped[str] = mapped_column(String(36), primary_key=True)
    customer: Mapped[str] = mapped_column(String(50), index=True)
    product_id: Mapped[int] = mapped_column(ForeignKey("products.id"), unique=True)
    vin: Mapped[str] = mapped_column(String(17), unique=True)


class Appointment(Base):
    __tablename__ = "appointments"
    id: Mapped[str] = mapped_column(String(36), primary_key=True)
    vehicle_id: Mapped[str] = mapped_column(ForeignKey("vehicles.id"))
    service: Mapped[str] = mapped_column(String(30))
    starts_at: Mapped[datetime] = mapped_column(DateTime)
    status: Mapped[str] = mapped_column(String(20))


class BookingSlot(Base):
    __tablename__ = "booking_slots"
    starts_at: Mapped[datetime] = mapped_column(DateTime, primary_key=True)
    bay: Mapped[int] = mapped_column(Integer, primary_key=True)
    vehicle_id: Mapped[str] = mapped_column(ForeignKey("vehicles.id"))
    appointment_id: Mapped[str] = mapped_column(ForeignKey("appointments.id"), unique=True)
    __table_args__ = (
        UniqueConstraint("starts_at", "vehicle_id"),
        CheckConstraint("bay BETWEEN 1 AND 3"),
    )


def build_engine(url=None):
    if url:
        engine = create_engine(url)
    elif os.getenv("SQL_SERVER"):
        from azure.identity import DefaultAzureCredential

        credential = DefaultAzureCredential()
        connection = URL.create(
            "mssql+pyodbc", host=os.environ["SQL_SERVER"], port=1433,
            database=os.getenv("SQL_DATABASE", "autos"),
            query={
                "driver": "ODBC Driver 18 for SQL Server",
                "Encrypt": "yes", "TrustServerCertificate": "no",
                "Connection Timeout": "30",
            },
        )
        engine = create_engine(connection, pool_pre_ping=True, pool_recycle=1200)

        @event.listens_for(engine, "do_connect")
        def inject_token(dialect, conn_rec, cargs, cparams):
            cargs[0] = cargs[0].replace(";Trusted_Connection=Yes", "")
            token = credential.get_token(
                "https://database.windows.net/.default"
            ).token.encode("utf-16-le")
            cparams["attrs_before"] = {1256: struct.pack(f"<I{len(token)}s", len(token), token)}
    else:
        engine = create_engine("sqlite:///autos.db")
    if engine.dialect.name == "sqlite":
        @event.listens_for(engine, "connect")
        def sqlite_constraints(connection, record):
            connection.execute("PRAGMA foreign_keys=ON")
            connection.execute("PRAGMA busy_timeout=10000")
    return engine


def sessions(engine):
    return sessionmaker(engine, expire_on_commit=False)
