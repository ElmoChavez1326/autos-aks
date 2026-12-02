import os
import re
import uuid

from sqlalchemy import text

from db import Base, build_engine
from seed import seed


def bootstrap(engine, identity_name, object_id):
    if not re.fullmatch(r"[a-zA-Z0-9_-]{3,128}", identity_name):
        raise ValueError("Nombre de identidad no valido")
    object_id = str(uuid.UUID(object_id))
    seed(engine)
    with engine.begin() as connection:
        exists = connection.scalar(
            text("SELECT COUNT(*) FROM sys.database_principals WHERE name=:name"),
            {"name": identity_name},
        )
        if not exists:
            connection.execute(text(
                f"CREATE USER [{identity_name}] FROM EXTERNAL PROVIDER WITH OBJECT_ID='{object_id}'"
            ))
        # Restrict DML to these tables; the application cannot create schemas or users.
        for table in Base.metadata.sorted_tables:
            connection.execute(text(
                f"GRANT SELECT, INSERT, UPDATE, DELETE ON OBJECT::dbo.[{table.name}] TO [{identity_name}]"
            ))
    print("Schema, seed idempotente y permisos DML de identidad configurados.")


if __name__ == "__main__":
    if not os.getenv("SQL_SERVER"):
        raise SystemExit("SQL_SERVER es obligatorio; ejecutar desde red privada como administrador Entra.")
    bootstrap(build_engine(), os.environ["APP_IDENTITY_NAME"], os.environ["APP_IDENTITY_OBJECT_ID"])
