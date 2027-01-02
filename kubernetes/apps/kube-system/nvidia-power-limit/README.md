# nvidia-power-limit

Caps the tower's RTX 3090 at 250W instead of 370W, so that `ups-main` (1050W) can
carry it together with the rest of the rack. Talos has no setting for this and
the card forgets its limit at a reboot, so a DaemonSet sets it and checks it
every 15 seconds.

To change it, set `POWER_LIMIT_WATTS` (100 to 380). Removing the app gives the
card its default back.

## What the trial showed

Four days at 250W in December 2026, against the ten days before at 370W:

| | 370W | 250W |
| --- | --- | --- |
| UPS load, highest | 117% | 96% |
| UPS load, average while streaming | 78% | 61% |
| Minutes at 100% load or more | 23 | 0 |
| GPU temperature, highest | 82°C | 73°C |
| Strata, short prompt | 221 tokens/s | 191 tokens/s |
| Strata, 4 streams together | 251 tokens/s | 238 tokens/s |

Games lost a little performance. The trial had only 24 streaming minutes with the
GPU at 50% or more, so a long, heavy game could still load the UPS further.
