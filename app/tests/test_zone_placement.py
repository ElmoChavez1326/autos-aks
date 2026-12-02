import json
import shutil
import subprocess
import unittest
from pathlib import Path

import yaml


@unittest.skipUnless(shutil.which("pwsh"), "Requiere PowerShell 7.")
class ZonePlacement(unittest.TestCase):
    def run_powershell(self, body):
        common = Path(__file__).resolve().parents[2] / "scripts" / "common.ps1"
        return subprocess.run(
            ["pwsh", "-NoProfile", "-NonInteractive", "-Command",
             f". '{str(common).replace(chr(39), chr(39) * 2)}'\n{body}"],
            capture_output=True, text=True, timeout=30,
        )

    def test_manifest_tracks_selected_zones(self):
        for zones in ([], ["2"], ["1", "3"], ["1", "2", "3"]):
            with self.subTest(zones=zones):
                array = "@(" + ",".join(f"'{zone}'" for zone in zones) + ")"
                result = self.run_powershell(
                    "Get-AppManifest -Image 'demo.azurecr.io/autos:demo' "
                    "-ClientId '00000000-0000-0000-0000-000000000001' "
                    "-SqlServer 'demo.database.windows.net' -Location 'canadacentral' "
                    f"-Zones {array}"
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertNotIn("${", result.stdout)
                deployment = next(doc for doc in yaml.safe_load_all(result.stdout)
                                  if doc["kind"] == "Deployment")
                pod = deployment["spec"]["template"]["spec"]
                if not zones:
                    self.assertNotIn("affinity", pod)
                    self.assertFalse(any(c["topologyKey"] == "topology.kubernetes.io/zone"
                                         for c in pod["topologySpreadConstraints"]))
                    continue
                self.assertEqual(pod["topologySpreadConstraints"][0]["minDomains"], len(zones))
                affinity = pod["affinity"]["nodeAffinity"]["requiredDuringSchedulingIgnoredDuringExecution"]
                labels = affinity["nodeSelectorTerms"][0]["matchExpressions"][0]["values"]
                self.assertEqual(labels, [f"canadacentral-{zone}" for zone in zones])

    def test_live_placement_checks_zone_identity_not_only_count(self):
        for expected, observed, allowed in (
            ([], ["1"], True),
            ([], [], False),
            (["2"], ["2"], True),
            (["1", "3"], ["1", "3"], True),
            (["1", "2", "3"], ["1", "2", "3"], True),
            (["1"], ["2"], False),
            (["1", "2"], ["1"], False),
            (["1"], [], False),
        ):
            with self.subTest(expected=expected, observed=observed):
                fixture = {
                    "expected": [f"canadacentral-{zone}" for zone in expected],
                    "pods": {"items": [
                        {"status": {"phase": "Running"}, "spec": {"nodeName": f"node-{zone}"}}
                        for zone in observed
                    ]},
                    "nodes": {"items": [
                        {"metadata": {"name": f"node-{zone}", "labels": {
                            "topology.kubernetes.io/zone": f"canadacentral-{zone}",
                        }}} for zone in observed
                    ]},
                }
                data = json.dumps(fixture).replace("'", "''")
                result = self.run_powershell(
                    f"$data = ConvertFrom-Json '{data}'\n"
                    "Assert-AppZonePlacement -ExpectedZoneLabels $data.expected "
                    "-Pods $data.pods -Nodes $data.nodes"
                )
                self.assertEqual(result.returncode == 0, allowed, result.stderr)
                if not allowed:
                    self.assertIn("no coinciden" if expected else "No hay pods Running", result.stderr)
