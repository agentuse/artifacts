# Search latency after the new index

The slowest 5% of searches now take **96 ms**, down from 840 ms.

| | Before | After |
| --- | ---: | ---: |
| Typical | 210 ms | 24 ms |
| Slowest 5% | 840 ms | 96 ms |
| Database load | 62% | 19% |

Measured over 24 hours on production traffic. No query got slower.
