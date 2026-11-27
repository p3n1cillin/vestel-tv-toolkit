import os
import unittest
from unittest.mock import patch

import mb120_discovery as discovery

discovery.TV_MAC = "02:00:00:aa:bb:cc"


class DiscoveryTests(unittest.TestCase):
    def test_exact_mac_only(self):
        entries = """
  192.168.0.119 d0-12-55-1a-b7-70 dynamic
  192.168.0.120 02-00-00-AA-BB-CC dynamic
  192.168.0.121 02-00-00-aa-bb-cc0 dynamic
  192.168.0.122 02-00-00-aa-bb-cd dynamic
"""
        self.assertEqual(discovery.tv_addresses(entries), ["192.168.0.120"])

    def test_cache_hit_does_not_scan(self):
        with patch.dict(os.environ, {}, clear=True), \
             patch.object(discovery, "_arp_addresses", return_value=["192.168.0.120"]), \
             patch.object(discovery, "_reachable", return_value=True), \
             patch.object(discovery, "_refresh") as refresh:
            self.assertEqual(discovery.find_tv_host(), "192.168.0.120")
            refresh.assert_not_called()

    def test_refresh_checks_identity_before_service(self):
        with patch.dict(os.environ, {}, clear=True), \
             patch.object(discovery, "_arp_addresses", side_effect=[[], ["192.168.0.120"]]), \
             patch.object(discovery, "_reachable", return_value=True) as reachable, \
             patch.object(discovery, "_refresh"):
            self.assertEqual(discovery.find_tv_host(), "192.168.0.120")
            reachable.assert_called_once_with("192.168.0.120", (2222, 1986))

    def test_explicit_environment_override(self):
        with patch.dict(os.environ, {"TV_HOST": "192.168.77.2"}), \
             patch.object(discovery, "_arp_addresses") as arp:
            self.assertEqual(discovery.find_tv_host(), "192.168.77.2")
            arp.assert_not_called()


if __name__ == "__main__":
    unittest.main()
