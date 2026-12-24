#!/usr/bin/env python3
"""Build the seventh CPC probe disk with sjasmplus. RUN"P7 starts it."""
from crtc_probe6 import main

if __name__ == '__main__':
    main(7, b'PROBE7 IVM', __doc__)
