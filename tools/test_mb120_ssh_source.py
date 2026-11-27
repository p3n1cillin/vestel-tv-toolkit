"""Keep direct-cable binding optional without weakening SSH identity checks."""
import argparse
import unittest
from unittest.mock import patch

from mb120_ssh import connect_socket


class SourceBindingTests(unittest.TestCase):
    @patch("mb120_ssh.socket.create_connection")
    def test_existing_callers_do_not_require_a_source_field(self, connect):
        args = argparse.Namespace(host="192.168.0.120", port=2222)
        self.assertIs(connect_socket(args), connect.return_value)
        connect.assert_called_once_with((args.host, 2222), timeout=6, source_address=None)

    @patch("mb120_ssh.socket.create_connection")
    def test_cable_uses_the_selected_pc_address(self, connect):
        args = argparse.Namespace(host="169.254.62.61", port=2222, source_address="169.254.62.60")
        self.assertIs(connect_socket(args), connect.return_value)
        connect.assert_called_once_with((args.host, 2222), timeout=6, source_address=(args.source_address, 0))


if __name__ == "__main__":
    unittest.main()
