# ipmi-exporter

Reads the sensors of tank's server (an R730xd) through its iDRAC. It has its own
read-only iDRAC account, because `idrac-fan-controller`'s account can change the
fans.

## What is normal

| Sensor | Ids | Normal |
| --- | --- | --- |
| Fans | Fan1 to Fan6, redundancy 62 | 5,520 to 5,640 RPM, which is 25% |
| CPU temperature | 26, 27 | 52°C at most in two weeks |
| Power supplies | status 96, 97; power good 68, 69 | both on 120 V, 0.6 to 0.8 A |
| Event log | | 63 entries of 1,024 on 2026-12-05 |

Ids 59, 89 and 90 always read critical, probably because the parts they watch are
not installed. The alert for "every other sensor" leaves them out.

`idrac-fan-controller` holds the fans at 25% up to 45°C, raises them to 70% at
65°C, and above that hands them back to Dell.

## When every collector fails

`IpmiCollectorsAllFailing` needs a quick answer, because it can blind the fan
controller. On 2026-12-05 iDRAC refused this exporter's account. The failed logins
used up iDRAC's sessions, so about half of the fan controller's readings failed.
It takes a failed reading as 0°C and sets the fans to 25%, even for a hot CPU.

The exporter's log says which fault it is:

- **`username invalid` or `BMC busy`:** scale the exporter to 0 to free the
  sessions, then fix the account. `IpmiExporterAbsent` fires while it is off, which
  is expected.
- **Timeouts:** a network rule blocks it. Look at `pods-deny-idrac`, and leave the
  exporter running.
