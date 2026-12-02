import json
import re
import subprocess
import urllib.request
from pathlib import Path

import jsonschema
import yaml

ROOT = Path(__file__).resolve().parents[1]


def validate(zone_count):
    common = str(ROOT / "scripts" / "common.ps1").replace("'", "''")
    zones = "@(" + ",".join(f"'{zone}'" for zone in range(1, zone_count + 1)) + ")"
    result = subprocess.run(
        ["pwsh", "-NoProfile", "-NonInteractive", "-Command",
         f". '{common}'\n"
         "Get-AppManifest -Image 'demo.azurecr.io/autos-web@sha256:" + "a" * 64 + "' "
         "-ClientId '00000000-0000-0000-0000-000000000001' "
         "-SqlServer 'sqlmi-demo.example.database.windows.net' -Location 'westus3' "
         f"-Zones {zones}"],
        capture_output=True, text=True, timeout=30, check=True,
    )
    raw = result.stdout
    if re.search(r"\$\{", raw):
        raise ValueError("Variables de manifiesto sin resolver")
    cache = ROOT / ".artifacts" / "k8s-schemas"
    cache.mkdir(parents=True, exist_ok=True)
    count = 0
    for resource in yaml.safe_load_all(raw):
        api = resource["apiVersion"].split("/")
        suffix = "-" + api[0].split(".")[0] if len(api) == 2 else ""
        filename = f'{resource["kind"].lower()}{suffix}-{api[-1]}.json'
        path = cache / filename
        if not path.exists():
            url = "https://raw.githubusercontent.com/yannh/kubernetes-json-schema/master/v1.34.0-standalone-strict/" + filename
            with urllib.request.urlopen(url, timeout=30) as response:
                path.write_bytes(response.read())
        schema = json.loads(path.read_text(encoding="utf-8"))
        jsonschema.Draft4Validator(schema).validate(resource)
        count += 1
    print(f"Kubernetes schemas v1.34.0 strict: {count} objetos validos para {zone_count} zona(s). No equivale a server-side dry run.")


if __name__ == "__main__":
    for zone_count in (0, 1, 2, 3):
        validate(zone_count)
