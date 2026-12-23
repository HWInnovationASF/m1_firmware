import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'python'))
import read_control


class ReadControlTests(unittest.TestCase):
    def test_individual_and_all(self):
        commands = {'a': {'read_holding_tcp': {'x': [1, 2]}},
                    'b': {'read_input_tcp': {'y': [3, 4]}}}
        devices = {key: {'sunspec_poll_seconds': 2} for key in ('x', 'y')}
        readings = dict(commands)
        automation = dict(commands)
        result = read_control.filter_commands(commands, {'a'}, devices, readings, automation)
        for snapshot in (result, readings, automation):
            self.assertEqual(list(snapshot), ['b'])
        self.assertNotIn('sunspec_poll_seconds', devices['x'])
        self.assertEqual(devices['y']['sunspec_poll_seconds'], 2)
        self.assertFalse(read_control.filter_commands(commands, set(commands), devices, readings, automation))
        self.assertEqual(len(commands), 2)

    def test_separate_schedule_and_resume(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'read_pauses.json'
            with patch.object(read_control, 'STATE', path), patch.object(read_control, '_last', {}):
                self.assertFalse(read_control.paused())
                path.write_text(json.dumps({'schedule': ['s'], 'cml': ['a']}))
                self.assertEqual(read_control.paused(), {'a'})
                self.assertEqual(read_control.paused('schedule'), {'s'})
                path.write_text('{"schedule":[],"cml":[]}')
                self.assertFalse(read_control.paused())
