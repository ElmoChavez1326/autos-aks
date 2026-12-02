import ast
import json
import shutil
import subprocess
import unittest
from pathlib import Path


@unittest.skipUnless(shutil.which("pwsh"), "Requiere PowerShell 7.")
class PreflightSku(unittest.TestCase):
    def run_script(self, restrictions, deploy=False, node_size=None, missing=False,
                   zones=None, quota=100, available_zones=None,
                   sql_status="Available", mi_quota=960, encryption_state="Registered",
                   sql_network=(), group_exists=True):
        root = Path(__file__).resolve().parents[2]
        entry = root / "scripts" / ("deploy-infra.ps1" if deploy else "preflight.ps1")
        selected_size = node_size or "Standard_D4s_v4"
        fixtures = {
            "account": {"state": "Enabled"},
            "encryptionState": encryption_state,
            "groupExists": "true" if group_exists else "false",
            "resources": [
                {"name": name, "type": resource_type}
                for name, resource_type in (
                    ("nsg-autos-dev-sqlmi", "Microsoft.Network/networkSecurityGroups"),
                    ("rt-autos-dev-sqlmi", "Microsoft.Network/routeTables"),
                ) if name in sql_network
            ],
            "group": {"displayName": "demo-admins"},
            "versions": {"values": [{
                "version": "1.35", "isDefault": True, "isPreview": False,
                "patchVersions": {"1.35.9": {}},
            }]},
            "skus": [{
                "name": selected_size, "family": "standardDSv4Family",
                "restrictions": restrictions,
                "locationInfo": [{
                    "location": "WestUS3",
                    "zones": available_zones if available_zones is not None else ["1", "2", "3"],
                }],
                "capabilities": [
                    {"name": name, "value": value} for name, value in {
                        "vCPUs": "8" if node_size else "4", "MemoryGB": "16",
                        "CpuArchitectureType": "x64", "HyperVGenerations": "V1,V2",
                        "EncryptionAtHostSupported": "True",
                    }.items()
                ],
            }] if not missing else [],
            "usage": [
                {"name": {"value": name}, "limit": quota, "currentValue": 0}
                for name in ("standardDSv4Family", "cores")
            ],
            "caps": {"status": sql_status, "supportedManagedInstanceVersions": [{
                "status": "Default", "supportedEditions": [{
                    "name": "GeneralPurpose", "status": "Default", "isGeneralPurposeV2": False,
                    "supportedFamilies": [{
                        "sku": "GP_Gen5", "status": "Default",
                        "supportedLicenseTypes": [{"name": "LicenseIncluded", "status": "Default"}],
                        "supportedVcoresValues": [{
                            "value": 4, "status": "Available", "standaloneSupported": True,
                            "supportedStorageSizes": [{
                                "status": "Available",
                                "minValue": {"limit": 32, "unit": "Gigabytes"},
                                "maxValue": {"limit": 2, "unit": "Terabytes"},
                                "scaleSize": {"limit": 32, "unit": "Gigabytes"},
                            }],
                        }],
                    }],
                }],
            }]},
            "sqlUsage": {"value": [{
                "name": "SubscriptionSQLManagedInstanceStandardSeriesVCoreQuota",
                "properties": {"currentValue": 0, "limit": mi_quota},
            }]},
        }
        fixture_json = json.dumps(fixtures).replace("'", "''")
        options = ["-PlanOnly"] if deploy else []
        if node_size:
            options += ["-NodeVmSize", node_size]
        if zones is not None:
            options += ["-Zones", "@(" + ",".join(f"'{zone}'" for zone in zones) + ")"]
        script = f"""
$ErrorActionPreference = 'Stop'
$WarningPreference = 'SilentlyContinue'
$fixture = ConvertFrom-Json '{fixture_json}'
$global:AzureCalls = [Collections.Generic.List[object]]::new()
function az {{
    $global:LASTEXITCODE = 0
    $global:AzureCalls.Add(@($args))
    switch ("$($args[0]) $($args[1])") {{
        'account show' {{ ConvertTo-Json -InputObject $fixture.account -Depth 12 -Compress }}
        'feature show' {{ return $fixture.encryptionState }}
        'ad group' {{ ConvertTo-Json -InputObject $fixture.group -Depth 12 -Compress }}
        'aks get-versions' {{ ConvertTo-Json -InputObject $fixture.versions -Depth 12 -Compress }}
        'vm list-skus' {{ ConvertTo-Json -InputObject $fixture.skus -Depth 12 -Compress }}
        'vm list-usage' {{ ConvertTo-Json -InputObject $fixture.usage -Depth 12 -Compress }}
        'provider show' {{ return 'Registered' }}
        'rest --method' {{
            $data = if ($args[$args.IndexOf('--url') + 1] -like '*capabilities?*') {{ $fixture.caps }} else {{ $fixture.sqlUsage }}
            ConvertTo-Json -InputObject $data -Depth 20 -Compress
        }}
        'bicep build' {{ return }}
        'group exists' {{ return $fixture.groupExists }}
        'resource list' {{ ConvertTo-Json -InputObject @($fixture.resources) -Depth 12 -Compress }}
        'deployment group' {{ return }}
        default {{ throw "Unexpected command: $args" }}
    }}
}}
& '{str(entry).replace(chr(39), chr(39) * 2)}' `
    -SubscriptionId '00000000-0000-0000-0000-000000000001' `
    -AdminGroupObjectId '00000000-0000-0000-0000-000000000002' {' '.join(options)} | Out-Null
ConvertTo-Json -InputObject @($global:AzureCalls.ToArray()) -Depth 12 -Compress
"""
        return subprocess.run(
            ["pwsh", "-NoProfile", "-NonInteractive", "-Command", script],
            capture_output=True, text=True, timeout=30,
        )

    def test_restricted_sku_reports_azure_reason_and_location(self):
        result = self.run_script([{
            "reasonCode": "NotAvailableForSubscription",
            "type": "Location", "values": ["WestUS3"],
        }])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("NotAvailableForSubscription", result.stderr)
        self.assertIn("westus3", result.stderr.lower())
        self.assertIn("Standard_D4s_v4", result.stderr)

    def test_missing_default_sku_stops_before_deployment(self):
        result = self.run_script([], deploy=True, missing=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Standard_D4s_v4 no aparece", result.stderr)

    def test_unregistered_or_pending_host_encryption_stops_preflight(self):
        for state in ("NotRegistered", "Registering"):
            with self.subTest(state=state):
                result = self.run_script([], deploy=True, encryption_state=state)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(f"EncryptionAtHost no habilitado (estado={state})", result.stderr)
                self.assertIn("Microsoft.Compute", result.stderr)

    def test_existing_sql_network_parents_are_reused_independently(self):
        nsg = "nsg-autos-dev-sqlmi"
        routes = "rt-autos-dev-sqlmi"
        for resources in ((), (nsg,), (routes,), (nsg, routes)):
            with self.subTest(resources=resources):
                result = self.run_script([], deploy=True, sql_network=resources)
                self.assertEqual(result.returncode, 0, result.stderr)
                calls = json.loads(result.stdout)
                deployments = [call for call in calls if call[:2] == ["deployment", "group"]]
                self.assertEqual([call[2] for call in deployments], ["validate", "what-if"])
                for call in deployments:
                    self.assertIn(f"reuseSqlNsg={str(nsg in resources).lower()}", call)
                    self.assertIn(f"reuseSqlRoutes={str(routes in resources).lower()}", call)

    def test_plan_only_does_not_create_missing_resource_group(self):
        result = self.run_script([], deploy=True, group_exists=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("PlanOnly requiere un resource group existente", result.stderr)

    def assert_node_size_passed_to_arm(self, result, expected_size, zones=()):
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = json.loads(result.stdout)
        sku_call = next(call for call in calls if call[:2] == ["vm", "list-skus"])
        self.assertEqual(sku_call[sku_call.index("--size") + 1], expected_size)
        deployments = [call for call in calls if call[:2] == ["deployment", "group"]]
        self.assertEqual([call[2] for call in deployments], ["validate", "what-if"])
        for call in deployments:
            self.assertIn(f"nodeVmSize={expected_size}", call)
            zones_arg = next(arg for arg in call if arg.startswith("availabilityZones="))
            self.assertEqual(ast.literal_eval(zones_arg.split("=", 1)[1]), list(zones))

    def test_default_node_size_is_validated_and_passed_to_arm(self):
        self.assert_node_size_passed_to_arm(
            self.run_script([], deploy=True), "Standard_D4s_v4",
        )

    def test_explicit_node_size_is_validated_and_passed_to_arm(self):
        self.assert_node_size_passed_to_arm(
            self.run_script([], deploy=True, node_size="Standard_D8s_v4"),
            "Standard_D8s_v4",
        )

    def test_one_and_two_zones_reach_arm_with_correct_quota(self):
        for zones, quota in ((["2"], 12), (["1", "3"], 24)):
            with self.subTest(zones=zones):
                self.assert_node_size_passed_to_arm(
                    self.run_script([], deploy=True, zones=zones, quota=quota),
                    "Standard_D4s_v4", zones,
                )
        result = self.run_script([], deploy=True, zones=["1", "2"], quota=12)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("24 vCPU", result.stderr)

    def test_only_selected_zones_are_checked_for_restrictions(self):
        restriction = {
            "type": "Zone", "values": ["WestUS3"],
            "reasonCode": "NotAvailableForSubscription",
            "restrictionInfo": {"locations": ["WestUS3"], "zones": ["3"]},
        }
        self.assert_node_size_passed_to_arm(
            self.run_script([restriction], deploy=True, zones=["1", "2"]),
            "Standard_D4s_v4", ["1", "2"],
        )
        result = self.run_script([restriction], deploy=True, zones=["1", "2", "3"])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("NotAvailableForSubscription", result.stderr)

    def test_location_restriction_cannot_be_bypassed_by_reducing_zones(self):
        restriction = {
            "type": "Location", "values": ["WestUS3"],
            "reasonCode": "NotAvailableForSubscription",
        }
        for zones in ([], ["1", "2", "3"], ["1", "2"], ["2"]):
            with self.subTest(zones=zones):
                result = self.run_script([restriction], deploy=True, zones=zones)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("NotAvailableForSubscription", result.stderr)

    def test_missing_and_duplicate_zones_are_rejected(self):
        result = self.run_script([], deploy=True, zones=["3"], available_zones=["1", "2"])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("no disponible en zona 3", result.stderr)
        result = self.run_script([], deploy=True, zones=["1", "1"])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("no pueden repetirse", result.stderr)

    def test_regional_mode_ignores_zone_only_restrictions_but_requires_quota(self):
        restriction = {
            "type": "Zone", "values": ["WestUS3"],
            "reasonCode": "NotAvailableForSubscription",
            "restrictionInfo": {"locations": ["WestUS3"], "zones": ["1", "2", "3"]},
        }
        self.assert_node_size_passed_to_arm(
            self.run_script([restriction], deploy=True, zones=[], quota=12),
            "Standard_D4s_v4",
        )
        result = self.run_script([], deploy=True, zones=[], quota=11)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("12 vCPU", result.stderr)

    def test_sql_visible_is_not_available_even_when_children_are_available(self):
        result = self.run_script([], deploy=True, sql_status="Visible")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("SQL regional no habilitado", result.stderr)

    def test_vm_quota_does_not_replace_managed_instance_quota(self):
        result = self.run_script([], deploy=True, mi_quota=0)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("SQL MI Standard Series requiere 4", result.stderr)
