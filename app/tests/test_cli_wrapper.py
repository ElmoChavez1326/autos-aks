import json
import shutil
import subprocess
import unittest
from pathlib import Path


@unittest.skipUnless(shutil.which("pwsh"), "Requiere PowerShell 7.")
class AzureCliScoping(unittest.TestCase):
    def invoke(self, arguments):
        helper = Path(__file__).resolve().parents[2] / "scripts" / "common.ps1"
        script = (
            f". '{str(helper).replace(chr(39), chr(39) * 2)}'\n"
            "$SubscriptionId = '00000000-0000-0000-0000-000000000001'\n"
            "function az {\n"
            "  $global:LASTEXITCODE = 0\n"
            "  ConvertTo-Json -Compress -InputObject @($args)\n"
            "}\n"
            f"Invoke-Az -Arguments @({','.join(repr(arg) for arg in arguments)})\n"
        )
        result = subprocess.run(
            ["pwsh", "-NoProfile", "-NonInteractive", "-Command", script],
            capture_output=True, text=True, timeout=30,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def test_entra_group_query_does_not_receive_subscription(self):
        arguments = ["ad", "group", "show", "--group", "test-group", "-o", "json"]
        actual = self.invoke(arguments)
        self.assertEqual(actual[:len(arguments)], arguments)
        self.assertNotIn("--subscription", actual)
        self.assertIn("--only-show-errors", actual)

    def test_subscription_is_preserved_for_other_preflight_commands(self):
        for arguments in [
            ["account", "show", "-o", "json"],
            ["aks", "get-versions", "-l", "canadacentral"],
            ["rest", "--method", "get", "--url", "https://management.azure.com/"],
            ["bicep", "build", "--file", "main.bicep"],
        ]:
            with self.subTest(arguments=arguments):
                actual = self.invoke(arguments)
                self.assertEqual(actual[:len(arguments)], arguments)
                index = actual.index("--subscription")
                self.assertEqual(actual[index + 1], "00000000-0000-0000-0000-000000000001")
