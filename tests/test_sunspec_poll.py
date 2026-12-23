import sys
from pathlib import Path
import unittest
from threading import Lock
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'python'))
import sunspec_poll as poll


def registers():
    data = [0] * 500
    data[:4] = [0x5375, 0x6e53, 160, 28]
    data[4], data[10], data[21] = 65535, 1, 120
    data[32:34] = [403, 198]
    data[34], data[38] = 65535, 24
    data[45], data[53], data[229] = 65534, 32768, 77
    return data


class Client:
    auto_close = True

    def __init__(self):
        self.calls = []
        self.data = registers()
        self.closed = False

    def read_holding_registers(self, address, count):
        self.calls.append((address, count))
        start = address - 40000
        return self.data[start:start + count]

    def close(self):
        self.closed = True


class Tests(unittest.TestCase):
    def setUp(self):
        poll._states.clear()
        self.client = Client()
        self.device = dict(model='pvs100', ipaddress='localhost', sunspec_poll_seconds=2)

    def test_channels(self):
        c = self.client
        values, mppt = poll.read_currents(c, poll.discover(c))
        self.assertEqual(len(values), 24)
        self.assertEqual(values['in_dca_1'], -0.2)
        self.assertIsNone(values['in_dca_2'])
        self.assertAlmostEqual(values['in_dca_24'], 7.7)
        self.assertEqual(mppt, 12)
        self.assertLessEqual(max(n for _, n in c.calls), 100)
        self.assertIn('WARNING', poll.summary({'one': 0}, mppt))

    def test_no_mppt(self):
        c = self.client
        c.data[2] = 1
        c.data[232:234] = [65535, 0]
        self.assertIsNone(poll.read_currents(c, poll.discover(c))[1])

    def test_disabled(self):
        for override in [dict(model='other'), dict(sunspec_poll_seconds=0)]:
            poll.warmup('a', dict(self.device, **override), self.client, None)
        self.assertFalse(self.client.calls)

    def test_cycle(self):
        c = self.client
        lock = Lock()
        with patch.object(poll.time, 'monotonic', return_value=100) as clock:
            poll.warmup('a', self.device, c, lock)
            self.assertTrue(c.closed and c.auto_close)
            self.assertFalse(lock.locked())
            c.calls.clear()
            poll.warmup('a', self.device, c, lock)
            self.assertFalse(c.calls)
            clock.return_value = 103
            c.data = c.data[:150]
            poll.warmup('a', self.device, c, lock)
            self.assertEqual(c.calls[0], (40034, 100))
            self.assertTrue(c.auto_close)
            self.assertFalse(lock.locked())
            c.calls.clear()
            clock.return_value = 110
            poll.warmup('a', self.device, c, lock)
            self.assertFalse(c.calls)
            clock.return_value = 134
            c.data = registers()
            poll.warmup('a', self.device, c, lock)
            self.assertEqual(c.calls[0], (40000, 2))
