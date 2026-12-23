import ast
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import threading
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'python'))
import read_control


class BacnetPauseTest(unittest.TestCase):
    def test_idle_resume_and_real_failure(self):
        source = Path(__file__).resolve().parents[1] / 'python' / 'bacnet_collector.py'
        tree = ast.parse(source.read_text(encoding='utf-8-sig'))
        tree.body = [f for f in tree.body if isinstance(f, ast.FunctionDef) and
                     f.name in ('main', 'device_objects', 'expand_bacnet_command')]
        config = {'dvl.json': {'A': {'mode': 'bacnet', 'model': 'test'}},
                  'rgl.json': {'test': {'analogValue': {'1': {'name': 'temperature'}}}},
                  'cml.json': {'C1': {'analogValue': {'A': [1]}}}}
        timer = Mock()
        timer.time.return_value = 1
        reads = Mock(side_effect=[1, 0, 0, 0])
        published = Mock()
        env = dict(json=json, time=timer, local_ip='test', get_local_ip=lambda: 'test',
                   last_dvl=0, last_rgl=0, last_cml=0, last_alarm=0, last_focus=0,
                   last_value_lock=threading.Lock(), last_device_values={}, last_good_values={},
                   BACNET_NO_SUCCESS_LIMIT=3, BACNET_POLL_INTERVAL=3, MAX_THREADS=1,
                   ThreadPoolExecutor=ThreadPoolExecutor, process_device=reads,
                   get_mtime=lambda k: timer.sleep.call_count + 1 if k=='read_pauses.json' else 1,
                   read_file=lambda k: json.dumps(config.get(k, {})),
                   publish_to_py_multi=published, replace_negative_infinity=lambda x:x)
        for name in ('wait_for_local_ip','start_bacnet','touch_heartbeat','prefetch_targets',
                     'report_target_status','update_cross_device_calculations','print'):
            env[name] = Mock()
        exec(compile(tree, str(source), 'exec'), env)
        with patch.object(read_control, 'paused', side_effect=lambda: {'C1'} if timer.sleep.call_count < 5 else set()):
            with self.assertRaisesRegex(RuntimeError, 'no fresh values'):
                env['main']({})
        self.assertEqual(reads.call_count, 4)
        self.assertEqual(timer.sleep.call_count, 8)
        self.assertEqual(published.call_count, 8)
        self.assertEqual(env['prefetch_targets'].call_args_list[5].args[0], ['A'])
