"""Host-side SSM publication races exercised without a MiSTer."""

import base64
import struct
import unittest
from unittest.mock import Mock

from driver import CommandResult
from ssm_ring import SsmRingReader


class RingReadTest(unittest.TestCase):
    def test_mid_read_restart_discards_old_events(self):
        def ring_image(codes):
            records = [(code, seq) for seq, code in enumerate(codes)]
            records.extend([(0, 0)] * (64 - len(records)))
            header = struct.pack("<IIIB3x", 0x53534D31, 2 | 64 << 16, len(codes), 0)
            return header + b"".join(struct.pack("<QQ", code, seq) for code, seq in records)

        initial = ring_image([0x1234])
        before_restart = ring_image([0x1234, 0x0303])
        fresh = ring_image([0x0304])
        transport = Mock()
        transport.run_cmd.side_effect = [
            CommandResult(0, base64.b64encode(data).decode(), "")
            for data in (initial, initial[:16], before_restart, fresh[:16], fresh, fresh[:16])
        ]
        reader = SsmRingReader(transport)

        _, records = reader.poll()
        self.assertEqual([record.code for record in records], [0x1234])
        header, records = reader.poll()
        self.assertEqual(records, [])
        self.assertEqual(header.written, 1)
        self.assertEqual(reader.restarts, 1)
        self.assertEqual(reader.lost, 0)
        self.assertIsNone(reader.last_margin)

        _, records = reader.poll()
        self.assertEqual([(record.code, record.seq) for record in records], [(0x0304, 0)])
        self.assertEqual(reader.restarts, 1)
        self.assertEqual(reader.lost, 0)
