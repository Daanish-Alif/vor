"""Tests for the server: python -m unittest discover -s serve/tests -t ."""
import os as _os
import tempfile as _tempfile

# the servers the tests start register in a folder of their own, never the user's run lock and status file
_os.environ.setdefault("VOR_STATE", _tempfile.mkdtemp(prefix="vor-test-state-"))
