"""
Unit tests for the UI config's sso block, built from core-stack outputs.
Run from the repository root:
    python3 -m unittest discover -s scripts/tests -p 'test_generate_aws_config_sso.py' -v
build_sso_block is pure, so the tests pass plain dicts and make no AWS calls.
"""
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))

import generate_aws_config as gac  # noqa: E402

DOMAIN = "example-1234.auth.us-east-1.amazoncognito.com"


class BuildSsoBlockTest(unittest.TestCase):
    def test_full_sso_outputs_give_the_block(self):
        outputs = {
            "HostedUiDomain": DOMAIN,
            "SsoProviderName": "ExampleIdP",
            "SsoButtonLabel": "Sign in with Example",
        }
        self.assertEqual(
            gac.build_sso_block(outputs),
            {
                "enabled": True,
                "providerName": "ExampleIdP",
                "label": "Sign in with Example",
                "cognitoDomain": DOMAIN,
            },
        )

    def test_missing_hosted_ui_domain_gives_no_block(self):
        outputs = {
            "HostedUiDomain": None,
            "SsoProviderName": "ExampleIdP",
            "SsoButtonLabel": "Sign in with Example",
        }
        self.assertIsNone(gac.build_sso_block(outputs))

    def test_missing_label_falls_back_to_the_default(self):
        outputs = {"HostedUiDomain": DOMAIN, "SsoProviderName": "ExampleIdP"}
        self.assertEqual(gac.build_sso_block(outputs)["label"], "Sign in with SSO")

    def test_stack_without_sso_outputs_gives_no_block(self):
        self.assertIsNone(gac.build_sso_block({}))
        self.assertIsNone(gac.build_sso_block(None))


if __name__ == "__main__":
    unittest.main()
